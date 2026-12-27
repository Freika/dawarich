# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'User archive actual extraction size' do
  let(:user) { create(:user) }

  around do |example|
    Dir.mktmpdir('archive-size-limit') do |directory|
      @directory = Pathname.new(directory)
      example.run
    end
  end

  before { stub_const('Users::ImportData::MAX_ENTRY_SIZE', 1024) }

  def archive(size, declared_size: size)
    path = @directory.join('archive.zip')
    Zip::OutputStream.open(path) do |zip|
      zip.put_next_entry('payload.txt')
      zip.write('x' * size)
    end
    bytes = File.binread(path)
    central_directory = bytes.index("PK\x01\x02".b)
    bytes[central_directory + 24, 4] = [declared_size].pack('V')
    File.binwrite(path, bytes)
    path
  end

  def multi_entry_archive(entries)
    path = @directory.join('multiple.zip')
    Zip::OutputStream.open(path) do |zip|
      entries.each do |name, content|
        zip.put_next_entry(name)
        zip.write(content)
      end
    end
    path
  end

  def extractor(path)
    service = Users::ImportData.new(user, path)
    service.instance_variable_set(:@import_directory, @directory.join('extracted'))
    service
  end

  it 'rejects an understated ZIP size before writing beyond the actual-byte ceiling' do
    path = archive(4096, declared_size: 1)
    Zip::File.open(path) { |zip| expect(zip.entries.sole.size).to eq(1) }

    expect { extractor(path).send(:extract_archive) }.to raise_error(Zip::EntrySizeError)
    expect(File.size(@directory.join('extracted/payload.txt'))).to be <= 1024
  end

  [1023, 1024].each do |size|
    it "extracts a legitimate #{size}-byte entry intact" do
      extractor(archive(size)).send(:extract_archive)

      expect(File.binread(@directory.join('extracted/payload.txt'))).to eq('x' * size)
    end
  end

  it 'cleans up the restore directory after detecting a forged size' do
    service = Users::ImportData.new(user, archive(4096, declared_size: 1))

    expect { service.import }.to raise_error(Zip::EntrySizeError)
    expect(service.instance_variable_get(:@import_directory)).not_to exist
    expect(user.notifications.where(kind: :error)).to exist
  end

  it 'counts directories and empty files before opening the full entry list' do
    stub_const('Users::ImportData::MAX_ENTRIES', 2)
    path = multi_entry_archive('files/' => '', 'files/a' => '', 'files/b' => '')
    expect(Zip::File).not_to receive(:open)

    expect { extractor(path).send(:extract_archive) }.to raise_error(/Too many entries/)
  end

  it 'accepts the exact total and entry limits, including a final empty file' do
    stub_const('Users::ImportData::MAX_ENTRIES', 3)
    stub_const('Users::ImportData::MAX_TOTAL_SIZE', 8)
    path = multi_entry_archive('a' => '1234', 'b' => '5678', 'c' => '')

    extractor(path).send(:extract_archive)

    expect(@directory.join('extracted/b').read).to eq('5678')
    expect(@directory.join('extracted/c').size).to eq(0)
  end

  it 'rejects a valid entry that would exceed the total archive budget' do
    stub_const('Users::ImportData::MAX_TOTAL_SIZE', 8)
    path = multi_entry_archive('a' => '1234', 'b' => '56789')

    expect { extractor(path).send(:extract_archive) }.to raise_error(/maximum total size/)
    expect(@directory.join('extracted/a').read).to eq('1234')
    expect(@directory.join('extracted/b')).not_to exist
  end

  it 'rejects an understated final entry without exceeding the remaining budget' do
    stub_const('Users::ImportData::MAX_TOTAL_SIZE', 8)
    path = multi_entry_archive('a' => '1234', 'b' => '56789')
    bytes = File.binread(path)
    bytes[bytes.rindex("PK\x01\x02".b) + 24, 4] = [1].pack('V')
    File.binwrite(path, bytes)

    expect { extractor(path).send(:extract_archive) }.to raise_error(Zip::EntrySizeError)
    expect(@directory.join('extracted/b').size).to be <= 4
  end

  it 'rejects excessive expansion and cleans up before processing any data' do
    stub_const('Users::ImportData::MAX_EXPANSION_RATIO', 1)
    stub_const('Users::ImportData::EXPANSION_ALLOWANCE', 0)
    service = Users::ImportData.new(user, multi_entry_archive('a' => 'x' * 1000))
    expect(service).not_to receive(:process_archive_data)

    expect { service.import }.to raise_error(/expansion/)
    expect(service.instance_variable_get(:@import_directory)).not_to exist
  end

  it 'limits the manifest before format detection reads it into memory' do
    stub_const('Users::ImportData::MAX_MANIFEST_SIZE', 10)
    path = multi_entry_archive('manifest.json' => '{"format_version":2}')

    expect { extractor(path).send(:extract_archive) }.to raise_error(/manifest.json exceeds/)
    expect(@directory.join('extracted/manifest.json')).not_to exist
  end

  it 'rolls back earlier batches and removes temporary files after an oversized record' do
    stub_const('Users::ImportData::V2Handler::MAX_BATCH_BYTES', 30)
    path = multi_entry_archive(
      'manifest.json' => '{"format_version":2}',
      'tags.jsonl' => %({"name":"Home"}\n{"name":"Office"}\n#{'x' * 31})
    )
    service = Users::ImportData.new(user, path)
    expect(Users::ImportData::Tags).to receive(:new).once.and_call_original

    expect { service.import }.to raise_error(/JSONL record/)
    expect(user.tags.reload).to be_empty
    expect(service.instance_variable_get(:@import_directory)).not_to exist
  end
end
