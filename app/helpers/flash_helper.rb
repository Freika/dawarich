# frozen_string_literal: true

module FlashHelper
  # A flash is text, except for visit conflicts (Places::Merge::VisitConflict#flash_message).
  def flash_content(message)
    return message unless message.is_a?(Hash)

    render 'places/visit_conflicts', conflicts: message['visit_conflicts'], unlisted: message['unlisted']
  end

  def flash_alert_class(type)
    case type.to_sym
    when :notice, :success then 'alert-success'
    when :alert, :error then 'alert-error'
    when :warning then 'alert-warning'
    else 'alert-info'
    end
  end

  def flash_icon(type)
    case type.to_sym
    when :notice, :success then icon 'circle-check'
    when :alert, :error then icon 'circle-x'
    when :warning then icon 'circle-alert'
    else
      icon 'info'
    end
  end
end
