# frozen_string_literal: true

class Api::V1::ImportsController < ApiController
  ALLOWED_EXTENSIONS = %w[.gpx .geojson .json .kml .kmz .rec .csv .tcx .fit .zip].freeze

  before_action :authenticate_active_api_user!, only: %i[create]
  before_action :require_write_api!, only: %i[create]
  before_action :validate_points_limit, only: %i[create]
  before_action :validate_file_type, only: %i[create]

  def index
    imports = current_api_user
              .imports
              .select(:id, :name, :source, :status, :created_at, :processed, :points_count, :error_message)
              .order(created_at: :desc)
              .page(params[:page])
              .per([params.fetch(:per_page, 25).to_i, 100].min)

    Import.load_stored_counts(imports)
    set_pagination_headers(imports)

    render json: imports.map { |i| serialize_import(i) }
  end

  def show
    import = current_api_user.imports.find(params[:id])
    Import.load_stored_counts([import])

    render json: serialize_import(import)
  end

  def create
    unless params[:file].is_a?(ActionDispatch::Http::UploadedFile)
      render json: { error: I18n.t('controllers.api.v1.imports.missing_required_parameter_file') },
             status: :unprocessable_entity and return
    end

    uploaded_file = params[:file]
    import_name = current_api_user.imports.unique_name(uploaded_file.original_filename)

    import = current_api_user.imports.build(name: import_name)
    import.file.attach(
      io: uploaded_file.tempfile,
      filename: uploaded_file.original_filename,
      content_type: Marcel::MimeType.for(name: uploaded_file.original_filename) || 'application/octet-stream'
    )

    if import.save
      render json: serialize_import(import), status: :created
    else
      render json: { error: import.errors.full_messages.join(', ') }, status: :unprocessable_entity
    end
  rescue ActiveRecord::RecordInvalid => e
    render json: { error: e.record.errors.full_messages.join(', ') }, status: :unprocessable_entity
  rescue StandardError => e
    Rails.logger.error "API Import error: #{e.message}\n#{e.backtrace&.first(5)&.join("\n")}"
    ExceptionReporter.call(e)
    render json: { error: I18n.t('controllers.api.v1.imports.an_error_occurred_while_processing_the_import') },
           status: :internal_server_error
  end

  private

  def validate_file_type
    return unless params[:file].is_a?(ActionDispatch::Http::UploadedFile)

    ext = File.extname(params[:file].original_filename).downcase
    return if ALLOWED_EXTENSIONS.include?(ext)

    render json: {
      error: I18n.t(
        'controllers.api.v1.imports.unsupported_file_type_ext_allowed_join',
        ext: ext,
        allowed: ALLOWED_EXTENSIONS.join(', ')
      )
    }, status: :unprocessable_entity
  end

  def serialize_import(import)
    {
      id: import.id,
      name: import.name,
      source: import.source,
      status: import.status,
      partial: import.partial_import?,
      created_at: import.created_at,
      points_count: import.completed? ? import.stored_count : import.points_count,
      processed: import.processed,
      error_message: import.error_message
    }
  end
end
