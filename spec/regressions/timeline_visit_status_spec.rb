# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Timeline visit status', type: :view do
  before { allow(view).to receive(:current_user).and_return(create(:user)) }

  %w[confirmed suggested].each do |status|
    it "identifies a #{status} visit independently of its confidence" do
      entry = {
        visit_id: 7, name: 'Cafe', status:, confidence_band: 'high', tags: [], point_count: 12,
        started_at: '2026-10-16T09:00:00Z', ended_at: '2026-10-16T09:30:00Z', duration: 30
      }

      render partial: 'map/timeline_feeds/visit_entry', locals: { entry: }

      row = Nokogiri::HTML.fragment(rendered).at_css('.visit-row')
      label = I18n.t("statuses.#{status}")
      expect(row['data-status']).to eq(status)
      expect(row['aria-label']).to include('Cafe', label)
      expect(row.at_css('.visit-status-dot')['title']).to eq(label)
    end
  end
end
