# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'OpenAPI authentication' do
  let(:document) { YAML.load_file(Rails.root.join('swagger/v1/swagger.yaml')) }
  let(:paths) { document.fetch('paths') }
  let(:bearer) { { 'bearer_auth' => [] } }

  it 'uses the HTTP bearer scheme instead of exposing credentials as parameters' do
    schemes = document.dig('components', 'securitySchemes')
    expect(schemes.fetch('bearer_auth')).to include('type' => 'http', 'scheme' => 'bearer')
    expect(schemes).not_to have_key('api_key')

    paths.each_value do |path|
      [path, *path.values.grep(Hash)].each do |item|
        names = item.fetch('parameters', []).pluck('name')
        expect(names).not_to include('api_key')
        expect(names).not_to include('Authorization')
      end
    end
  end

  it 'requires a bearer token except on public, callback and shared operations' do
    exceptions = {
      'get' => %w[health],
      'post' => %w[
        auth/apple auth/google auth/login auth/otp_challenge auth/register subscriptions/callback users/exist
      ]
    }
    paths.each do |path, item|
      endpoint = path.delete_prefix('/api/v1/')
      item.slice('get', 'post', 'put', 'patch', 'delete', 'head', 'options', 'trace').each do |method, operation|
        security = operation['security']
        if exceptions.fetch(method, []).include?(endpoint)
          expect(security).to be_blank
        elsif method == 'get' && %w[maps/hexagons maps/hexagons/bounds].include?(endpoint)
          expect(security).to eq([bearer, {}])
        else
          expect(security).to eq([bearer]), "#{method} #{path} must declare bearer authentication"
        end
      end
    end
  end
end
