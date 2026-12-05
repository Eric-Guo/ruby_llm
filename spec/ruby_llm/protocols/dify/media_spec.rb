# frozen_string_literal: true

require 'spec_helper'

RSpec.describe RubyLLM::Protocols::Dify::Media do
  it 'rejects local files that reach rendering without an upload' do
    attachment = RubyLLM::Attachment.new(StringIO.new('local'), filename: 'notes.txt')

    expect { described_class.render_files([attachment]) }.to raise_error(RubyLLM::UnsupportedAttachmentError)
  end
end
