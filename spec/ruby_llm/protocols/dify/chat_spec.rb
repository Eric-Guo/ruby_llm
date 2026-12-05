# frozen_string_literal: true

require 'spec_helper'

RSpec.describe RubyLLM::Protocols::Dify::Chat do
  def parse(body)
    described_class.parse_completion_body(body, raw: nil)
  end

  it 'preserves whitespace and metadata usage in an ordinary answer' do
    message = parse('answer' => '  Hello  ', 'model' => 'dify-chat',
                    'metadata' => { 'usage' => { 'prompt_tokens' => 8, 'completion_tokens' => 3 } })

    expect(message.content).to eq('  Hello  ')
    expect(message.thinking).to be_nil
    expect(message.model).to eq('dify-chat')
    expect(message.tokens.input).to eq(8)
    expect(message.tokens.output).to eq(3)
  end

  it 'accepts an absent answer' do
    message = parse({})

    expect(message.content).to be_nil
    expect(message.thinking).to be_nil
  end

  it 'extracts tagged reasoning without repeating it in the answer' do
    message = parse('answer' => '<think>First</think> Hello <think>Second</think>', 'reasoning' => 'Fallback')

    expect(message.content).to eq('Hello')
    expect(message.thinking.text).to eq('FirstSecond')
    expect(parse('answer' => '<think>Reason</think>').content).to be_nil
    expect(parse('answer' => '<think></think>Done').thinking).to be_nil
  end

  it 'reads content, reasoning and usage from a choice response' do
    message = parse('choices' => [{ 'message' => { 'content' => 'Hello', 'reasoning' => 'Reason' } }],
                    'usage' => { 'prompt_tokens' => 10, 'completion_tokens' => 4 })

    expect(message.content).to eq('Hello')
    expect(message.thinking.text).to eq('Reason')
    expect(message.tokens.input).to eq(10)
    expect(message.tokens.output).to eq(4)
  end

  %w[reasoning_content reasoning thinking thought].each do |field|
    it "reads #{field} from the answer or its metadata" do
      expect(parse(field => 'Direct', 'metadata' => { field => 'Nested' }).thinking.text).to eq('Direct')
      expect(parse('metadata' => { field => 'Nested' }).thinking.text).to eq('Nested')
    end
  end

  %w[thinking_signature reasoning_signature signature].each do |field|
    it "preserves the #{field} from the answer or its metadata" do
      expect(parse(field => 'direct', 'metadata' => { field => 'nested' }).thinking.signature).to eq('direct')
      expect(parse('metadata' => { field => 'nested' }).thinking.signature).to eq('nested')
    end
  end

  it 'joins thought fragments in order' do
    fragments = ['a', { 'thought' => 'b' }, { 'thinking' => 'c' }, { 'content' => 'd' }, { 'text' => 'e' }]

    expect(parse('thoughts' => fragments).thinking.text).to eq('abcde')
    expect(parse('metadata' => { 'thoughts' => fragments }).thinking.text).to eq('abcde')
    expect(parse('thoughts' => []).thinking).to be_nil
  end
end
