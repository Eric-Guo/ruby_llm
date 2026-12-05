# frozen_string_literal: true

require 'spec_helper'

RSpec.describe RubyLLM::Protocols::Dify::Streaming do
  describe 'stream completion' do
    include_context 'with configured RubyLLM'

    let(:message) { { event: 'message', answer: 'Hello', conversation_id: 'conversation-123' } }

    def stream(*events)
      body = events.map { |event| "data: #{event.to_json}\n\n" }.join
      stub_request(:post, %r{/v1/chat-messages\z})
        .to_return(body:, headers: { 'Content-Type' => 'text/event-stream' })

      protocol = RubyLLM::Protocols::Dify.new(RubyLLM::Providers::Dify.new(RubyLLM.config))
      messages = [RubyLLM::Message.new(role: :user, content: 'Hi')]
      protocol.complete(messages, tools: {}, temperature: nil) { |_chunk| nil }
    end

    it 'returns the answer and its conversation ID when Dify sends message_end' do
      expect(stream(message, { event: 'message_end' })).to have_attributes(content: 'Hello',
                                                                           conversation_id: 'conversation-123')
    end

    it 'raises when the connection closes before message_end' do
      expect { stream(message) }.to raise_error(RubyLLM::ConnectionError, 'Provider stream ended before completion')
    end
  end

  describe '.build_chunk' do
    it 'preserves Dify conversation, reasoning, and metadata usage' do
      chunk = described_class.build_chunk(
        'answer' => 'Hello',
        'conversation_id' => 'conversation-123',
        'metadata' => {
          'reasoning' => 'Let me think',
          'signature' => 'signature-123',
          'usage' => { 'prompt_tokens' => 3, 'completion_tokens' => 2 }
        },
        'usage' => { 'prompt_tokens' => 30, 'completion_tokens' => 20, 'thinking_tokens' => 4 }
      )

      expect(chunk.role).to eq(:assistant)
      expect(chunk.model).to be_nil
      expect(chunk.content).to eq('Hello')
      expect(chunk.conversation_id).to eq('conversation-123')
      expect(chunk.thinking.text).to eq('Let me think')
      expect(chunk.thinking.signature).to eq('signature-123')
      expect(chunk.tokens.input).to eq(3)
      expect(chunk.tokens.output).to eq(2)
      expect(chunk.tokens.thinking).to eq(4)
    end

    it 'preserves choice deltas and prefers their top-level usage' do
      chunk = described_class.build_chunk(
        'choices' => [{
          'delta' => {
            'content' => 'Hello',
            'reasoning_content' => 'Let me think',
            'reasoning_signature' => 'signature-123'
          }
        }],
        'conversation_id' => 'conversation-123',
        'usage' => {
          'prompt_tokens' => 3,
          'completion_tokens' => 2,
          'completion_tokens_details' => { 'reasoning_tokens' => 4 }
        },
        'metadata' => { 'usage' => { 'prompt_tokens' => 30, 'completion_tokens' => 20 } }
      )

      expect(chunk.role).to eq(:assistant)
      expect(chunk.content).to eq('Hello')
      expect(chunk.conversation_id).to eq('conversation-123')
      expect(chunk.thinking.text).to eq('Let me think')
      expect(chunk.thinking.signature).to eq('signature-123')
      expect(chunk.tokens.input).to eq(3)
      expect(chunk.tokens.output).to eq(2)
      expect(chunk.tokens.thinking).to eq(4)
    end

    it 'reads reasoning from an alternate choice delta field' do
      chunk = described_class.build_chunk('choices' => [{ 'delta' => { 'reasoning' => 'First' } }])

      expect(chunk.thinking.text).to eq('First')
    end
  end
end
