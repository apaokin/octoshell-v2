# frozen_string_literal: true

require 'json'
require 'net/http'
require 'uri'

module Sessions
  class DoiMetadata
    class Error < StandardError
      attr_reader :code, :provider, :retry_after

      def initialize(code, message = nil, provider: nil, retry_after: nil)
        @code = code
        @provider = provider
        @retry_after = retry_after
        super(message || code)
      end
    end

    DOI_PATTERN = %r{\A10\.\d{4,9}/\S+\z}i
    CSL_ACCEPT = 'application/vnd.citationstyles.csl+json'
    PROVIDER_LABELS = {
      'crossref' => 'Crossref',
      'openalex' => 'OpenAlex',
      'doi' => 'DOI.org'
    }.freeze

    def self.provider_label(provider)
      provider.to_s.split(',').map(&:strip).map { |code| PROVIDER_LABELS[code] || code }.join(', ')
    end

    def initialize(http_get: nil, email: nil)
      @http_get = http_get
      @email = email.presence || Rails.configuration.secrets[:email]
    end

    def lookup(raw_doi)
      doi = normalize_doi(raw_doi)
      raise Error.new('invalid_doi') unless doi.match?(DOI_PATTERN)

      errors = []
      encoded_doi = doi.split('/').map { |part| URI.encode_www_form_component(part) }.join('/')
      combined_fields = {}
      used_providers = []
      [
        ['crossref', "https://api.crossref.org/works/#{encoded_doi}", 'application/json',
         method(:parse_crossref)],
        ['openalex', "https://api.openalex.org/works/https://doi.org/#{doi}", 'application/json',
         method(:parse_openalex)],
        ['doi', "https://doi.org/#{doi}", CSL_ACCEPT, method(:parse_csl)]
      ].each do |provider, url, accept, parser|
        data = fetch(provider, url, accept)
        next if data.blank?

        fields = parser.call(data, doi)
        next if fields.blank?

        contributed = false
        fields.each do |key, value|
          next if value.blank?
          next if combined_fields[key].present?

          combined_fields[key] = value
          contributed = true
        end
        used_providers << provider if contributed && !used_providers.include?(provider)
      rescue Error => e
        errors << e
      end

      if combined_fields.present?
        providers = used_providers.join(',')
        return {
          doi: doi, provider: providers, provider_name: self.class.provider_label(providers),
          fields: combined_fields
        }
      end

      rate_limited = errors.select { |error| error.code == 'rate_limited' }
      if rate_limited.any?
        providers = rate_limited.map(&:provider).compact.uniq.join(',')
        retry_after = rate_limited.map(&:retry_after).compact.first
        raise Error.new('rate_limited', provider: providers, retry_after: retry_after)
      end

      code = errors.any? { |error| error.code == 'timeout' } ? 'timeout' : 'not_found'
      raise Error.new(code)
    end

    def lookup_for_field(card_field, raw_doi)
      result = lookup(raw_doi)
      {
        doi: result[:doi],
        provider: result[:provider],
        provider_name: result[:provider_name],
        values: map_values(card_field, result[:fields])
      }
    end

    private

    def normalize_doi(raw)
      raw.to_s.strip.sub(/\Adoi:\s*/i, '').sub(%r{\Ahttps?://(?:dx\.)?doi\.org/}i, '').strip
    end

    def user_agent
      return "Octoshell/1.0 (mailto:#{@email})" if @email.present?

      'Octoshell/1.0'
    end

    def fetch(provider, url, accept)
      headers = { 'Accept' => accept, 'User-Agent' => user_agent }
      status, body, response_headers = if @http_get
                                         @http_get.call(url, headers)
                                       else
                                         default_get(url, headers)
                                       end
      response_headers = (response_headers || {}).transform_keys { |key| key.to_s.downcase }
      if status.to_i == 429
        raise Error.new('rate_limited', provider: provider, retry_after: response_headers['retry-after'])
      end
      return nil if status == 404
      raise Error.new('service_unavailable') unless status.to_i.between?(200, 299)

      JSON.parse(body)
    rescue Timeout::Error, Net::OpenTimeout, Net::ReadTimeout
      raise Error.new('timeout', provider: provider)
    rescue JSON::ParserError, SocketError, SystemCallError
      raise Error.new('service_unavailable', provider: provider)
    end

    def default_get(url, headers, redirects = 3)
      uri = URI.parse(url)
      request = Net::HTTP::Get.new(uri)
      headers.each { |key, value| request[key] = value }
      response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https',
                                 open_timeout: 5, read_timeout: 8) do |http|
        http.request(request)
      end
      if response.is_a?(Net::HTTPRedirection) && redirects.positive? && response['location'].present?
        return default_get(URI.join(url, response['location']).to_s, headers, redirects - 1)
      end

      response_headers = {}
      response.each_header { |key, value| response_headers[key.downcase] = value }
      [response.code.to_i, response.body, response_headers]
    end

    def clean(value)
      text = value.to_s.strip
      text.empty? ? nil : text
    end

    def date_year(part)
      return nil unless part.is_a?(Hash)

      value = part.dig('date-parts', 0, 0)
      clean(value)
    end

    def crossref_year(message)
      date_year(message['published-print']) || date_year(message['published-online']) ||
        date_year(message['issued']) || date_year(message['created'])
    end

    def parse_crossref(payload, doi)
      message = payload['message']
      return {} unless message.is_a?(Hash)

      authors = Array(message['author']).map do |author|
        [clean(author['family']), clean(author['given'])].compact.join(', ')
      end.reject(&:blank?).join(' and ')
      type = case message['type'].to_s
             when 'journal-article' then 'journal_article'
             when 'proceedings-article', 'book-chapter', 'book-section', 'book-part', 'reference-entry'
               'collection_article'
             when 'book', 'monograph', 'edited-book' then 'monograph'
             end
      fields = {
        'doi' => clean(message['DOI']) || doi,
        'title' => clean(Array(message['title']).first),
        'author' => clean(authors),
        'publication_type' => type,
        'source' => clean(Array(message['container-title']).first || message['book-title']),
        'year' => crossref_year(message),
        'volume' => clean(message['volume']),
        'number' => clean(message['issue']),
        'pages' => clean(message['page'] || message['article-number']),
        'publisher' => clean(message['publisher']),
        'address' => clean(message['publisher-location']),
        'url' => clean(message['URL']) || "https://doi.org/#{doi}"
      }
      fields.compact
    end

    def parse_openalex(payload, doi)
      return {} unless payload.is_a?(Hash)

      authors = Array(payload['authorships']).map do |authorship|
        clean(authorship.dig('author', 'display_name'))
      end.reject(&:blank?).join(' and ')
      source = payload.dig('primary_location', 'source') || {}
      type = case payload['type'].to_s
             when 'book', 'monograph' then 'monograph'
             when 'book-chapter', 'proceedings-article' then 'collection_article'
             when 'journal-article' then 'journal_article'
             when 'article'
               source['type'].to_s == 'journal' ? 'journal_article' : 'collection_article'
             end
      biblio = payload['biblio'] || {}
      first_page = clean(biblio['first_page'])
      last_page = clean(biblio['last_page'])
      pages = if first_page && last_page && first_page != last_page
                "#{first_page}-#{last_page}"
              else
                first_page || last_page
              end
      fields = {
        'doi' => clean(payload['doi'])&.sub(%r{\Ahttps?://doi\.org/}i, '') || doi,
        'title' => clean(payload['title'] || payload['display_name']),
        'author' => clean(authors),
        'publication_type' => type,
        'source' => clean(source['display_name']),
        'year' => clean(payload['publication_year'] || payload['publication_date'].to_s[0, 4]),
        'volume' => clean(biblio['volume']),
        'number' => clean(biblio['issue']),
        'pages' => clean(pages),
        'publisher' => clean(source['host_organization_name']),
        'url' => clean(payload.dig('primary_location', 'landing_page_url')) || "https://doi.org/#{doi}"
      }
      fields.compact
    end

    def parse_csl(payload, doi)
      return {} unless payload.is_a?(Hash)

      authors = Array(payload['author']).map do |author|
        [clean(author['family']), clean(author['given'])].compact.join(', ')
      end.reject(&:blank?).join(' and ')
      type = case payload['type'].to_s
             when 'article-journal' then 'journal_article'
             when 'chapter', 'paper-conference', 'entry-encyclopedia' then 'collection_article'
             when 'book', 'monograph' then 'monograph'
             end
      issued = payload['issued']
      year = issued.is_a?(Hash) ? issued.dig('date-parts', 0, 0) : nil
      fields = {
        'doi' => clean(payload['DOI']) || doi,
        'title' => clean(payload['title']),
        'author' => clean(authors),
        'publication_type' => type,
        'source' => clean(payload['container-title']),
        'year' => clean(year),
        'volume' => clean(payload['volume']),
        'number' => clean(payload['issue']),
        'pages' => clean(payload['page']),
        'publisher' => clean(payload['publisher']),
        'address' => clean(payload['publisher-place']),
        'url' => clean(payload['URL']) || "https://doi.org/#{doi}"
      }
      fields.compact
    end

    def map_values(card_field, fields)
      card_field.children.each_with_object({}) do |child, values|
        next if child.action? || child.file? || child.ranking? || child.link?

        code = child.code.to_s.downcase
        value = fields[code]
        value = fields['source'] if value.blank? && code == 'journal'
        next if value.blank?

        if child.kind == 'select'
          option = (child.options.to_a + child.active_options).uniq.detect do |item|
            [item.code, item.name_ru, item.name_en].compact.map(&:to_s).include?(value.to_s)
          end
          value = option&.code
        end
        values[child.id.to_s] = value if value.present?
      end
    end
  end
end
