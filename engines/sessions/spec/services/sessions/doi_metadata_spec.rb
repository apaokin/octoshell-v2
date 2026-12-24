require 'main_spec_helper'

describe Sessions::DoiMetadata do
  let(:crossref_payload) do
    {
      message: {
        title: ['Тестовая статья'],
        author: [{ family: 'Иванов', given: 'И.И.' }, { family: 'Петров', given: 'П.П.' }],
        type: 'journal-article',
        'container-title' => ['Журнал'],
        'published-print' => { 'date-parts' => [[2024, 1, 1]] },
        volume: '10', issue: '2', page: '1-10',
        publisher: 'Издательство', 'publisher-location' => 'Москва',
        DOI: '10.1234/test', URL: 'https://doi.org/10.1234/test'
      }
    }
  end

  let(:openalex_payload) do
    {
      title: 'Статья из OpenAlex',
      authorships: [{ author: { display_name: 'Петров Пётр' } }],
      type: 'journal-article',
      publication_year: 2025,
      primary_location: { source: { display_name: 'OpenAlex Journal', type: 'journal' },
                          landing_page_url: 'https://openalex.org/W1' },
      biblio: { volume: '11', issue: '3', first_page: '20', last_page: '30' },
      doi: 'https://doi.org/10.1234/openalex'
    }
  end

  it 'loads metadata from Crossref and maps fields' do
    calls = []
    http_get = lambda do |url, headers|
      calls << [url, headers]
      [200, crossref_payload.to_json]
    end
    result = described_class.new(http_get: http_get, email: 'test@example.com').lookup('https://doi.org/10.1234/test')
    expect(result[:provider]).to eq('crossref')
    expect(result[:doi]).to eq('10.1234/test')
    expect(result[:fields]).to include(
      'title' => 'Тестовая статья',
      'author' => 'Иванов, И.И. and Петров, П.П.',
      'publication_type' => 'journal_article',
      'source' => 'Журнал',
      'year' => '2024',
      'volume' => '10',
      'number' => '2',
      'pages' => '1-10',
      'publisher' => 'Издательство',
      'address' => 'Москва'
    )
    expect(calls.first[1]['User-Agent']).to include('test@example.com')
  end

  it 'falls back to OpenAlex when Crossref returns 404' do
    http_get = lambda do |url, _headers|
      if url.include?('api.crossref.org')
        [404, '']
      else
        [200, openalex_payload.to_json]
      end
    end
    result = described_class.new(http_get: http_get).lookup('10.1234/openalex')
    expect(result[:provider]).to eq('openalex')
    expect(result[:fields]).to include(
      'title' => 'Статья из OpenAlex',
      'author' => 'Петров Пётр',
      'publication_type' => 'journal_article',
      'source' => 'OpenAlex Journal',
      'year' => '2025',
      'volume' => '11',
      'number' => '3',
      'pages' => '20-30'
    )
  end

  it 'enriches fields missing in Crossref from OpenAlex' do
    incomplete_crossref = crossref_payload.deep_dup
    incomplete_crossref[:message].delete(:author)
    incomplete_crossref[:message].delete(:page)
    http_get = lambda do |url, _headers|
      if url.include?('api.crossref.org')
        [200, incomplete_crossref.to_json]
      else
        [200, openalex_payload.to_json]
      end
    end
    result = described_class.new(http_get: http_get).lookup('10.14529/jsfi190201')
    expect(result[:provider]).to eq('crossref,openalex')
    expect(result[:provider_name]).to eq('Crossref, OpenAlex')
    expect(result[:fields]['title']).to eq('Тестовая статья')
    expect(result[:fields]['author']).to eq('Петров Пётр')
    expect(result[:fields]['pages']).to eq('20-30')
  end

  it 'falls back to another service when the first hits a rate limit' do
    http_get = lambda do |url, _headers|
      if url.include?('api.crossref.org')
        [429, '', { 'retry-after' => '60' }]
      else
        [200, openalex_payload.to_json]
      end
    end
    result = described_class.new(http_get: http_get).lookup('10.1234/openalex')
    expect(result[:provider]).to eq('openalex')
    expect(result[:provider_name]).to eq('OpenAlex')
  end

  it 'reports rate limit when all external services are exhausted' do
    http_get = lambda do |url, _headers|
      if url.include?('api.crossref.org')
        [429, '', { 'retry-after' => '60' }]
      else
        [429, '', { 'retry-after' => '120' }]
      end
    end
    expect { described_class.new(http_get: http_get).lookup('10.1234/limited') }
      .to raise_error(Sessions::DoiMetadata::Error) do |error|
        expect(error.code).to eq('rate_limited')
        expect(error.provider).to include('crossref', 'openalex', 'doi')
        expect(error.retry_after).to eq('60')
      end
  end

  it 'returns errors for invalid, missing and timed out DOI' do
    expect { described_class.new.lookup('not-a-doi') }
      .to raise_error(Sessions::DoiMetadata::Error) { |e| expect(e.code).to eq('invalid_doi') }

    not_found = described_class.new(http_get: ->(_url, _headers) { [404, ''] })
    expect { not_found.lookup('10.1234/missing') }
      .to raise_error(Sessions::DoiMetadata::Error) { |e| expect(e.code).to eq('not_found') }

    timeout = described_class.new(http_get: ->(_url, _headers) { raise Net::OpenTimeout })
    expect { timeout.lookup('10.1234/timeout') }
      .to raise_error(Sessions::DoiMetadata::Error) { |e| expect(e.code).to eq('timeout') }
  end

  it 'maps DOI fields to card child field ids and publication type option' do
    session = create(:session)
    survey = session.surveys.create!(name_ru: 'Опрос', name_en: 'Survey')
    card = survey.fields.create!(name_ru: 'Публикации', name_en: 'Publications', kind: 'cards')
    doi_field = card.children.create!(name_ru: 'DOI', name_en: 'DOI', kind: 'doi', code: 'doi')
    title_field = card.children.create!(name_ru: 'Название', name_en: 'Title', kind: 'text', code: 'title')
    type_field = card.children.create!(name_ru: 'Тип', name_en: 'Type', kind: 'select', code: 'publication_type',
                                       strict_collection: true)
    option = type_field.options.create!(code: 'journal_article', name_ru: 'Статья', name_en: 'Article')
    http_get = ->(_url, _headers) { [200, crossref_payload.to_json] }
    result = described_class.new(http_get: http_get).lookup_for_field(card, '10.1234/test')
    expect(result[:values][doi_field.id.to_s]).to eq('10.1234/test')
    expect(result[:values][title_field.id.to_s]).to eq('Тестовая статья')
    expect(result[:values][type_field.id.to_s]).to eq(option.code)
  end
end
