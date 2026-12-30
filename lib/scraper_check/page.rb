# frozen_string_literal: true

module ScraperCheck
  # Everything the "Are you human?" page needs. Nothing in it is escaped yet: a template of your own must do that.
  #
  #   action    where the form posts to
  #   style     the address of the style sheet
  #   failed    they tried, and it didn't work
  #   provider  {"script" => ..., "css_class" => ..., "field" => ...}
  #   contact   {"href" => ..., "text" => ...} or nil
  Page = Struct.new(:action, :style, :next, :why, :failed, :site_key, :provider, :contact, :lang, :words, :nonce, keyword_init: true) do
    # Where to go on to: a path on this site, or "/". Never another site.
    def self.next_path(text) = text.match?(%r{\A/(?![/\\])[^\\\x00-\x1f\x7f]*\z}) ? text : "/"

    # The best of our languages for an Accept-Language header.
    def self.language(accept)
      ours = Page::WORDS.keys.to_h { |tag| [tag.downcase, tag] }.merge("pt" => "pt-BR")
      best, how_much = "en", 0.0
      accept[0, 1000].split(",").each do |piece|
        tag, _, rest = piece.strip.downcase.partition(";")
        q = rest[/\A\s*q\s*=\s*([01](?:\.\d{0,3})?)\s*\z/, 1]
        next if rest != "" && q.nil?

        worth = q ? q.to_f : 1.0
        found = ours[tag] || ours[tag.split("-").first]
        best, how_much = found, worth if found && worth > how_much
      end
      best
    end

    # `contact` as {"href", "text"}, or nil. The text is empty for a page: the page has words for that.
    def self.contact_link(said)
      said = said.to_s.strip
      return {"href" => said, "text" => ""} if said.match?(%r{\A(/(?!/)\S*|https?://\S+)\z})

      plain = said.sub(/\A(mailto|tel):/, "")
      if plain.match?(%r{\A[^@\s/:?]+@[^@\s/:?]+\z})
        {"href" => "mailto:#{plain}", "text" => plain}
      elsif plain.match?(/\A\+?[\d\s().-]{5,}\z/)
        {"href" => "tel:#{plain.gsub(/[^\d+]/, "")}", "text" => plain}
      end
    end

    def html
      e = ->(text) { text.gsub(/[&<>"']/, Page::ESCAPES) }
      w = words.transform_values(&e)
      contact_line = contact && "\n  <p>#{w["cant"]} <a href=\"#{e[contact["href"]]}\">#{contact["text"].empty? ? w["contact"] : e[contact["text"]]}</a></p>"
      <<~HTML
        <!doctype html>
        <html lang="#{e[lang]}">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <title>#{w["title"]}</title>
          <link rel="stylesheet" href="#{e[style]}">
          <script src="#{e[provider["script"]]}"#{" nonce=\"#{e[nonce]}\"" unless nonce.empty?} async defer></script>
        </head>
        <body>
        <main>
          <h1>#{w["title"]}</h1>
          <p>#{w["intro"]}</p>#{"\n  <p class=\"error\" role=\"alert\">#{w["failed"]}</p>" if failed}
          <form method="post" action="#{e[action]}">
            <input type="hidden" name="next" value="#{e[self.next]}">
            <input type="hidden" name="why" value="#{e[why]}">
            <div class="#{e[provider["css_class"]]}" data-sitekey="#{e[site_key]}"></div>
            <button type="submit">#{w["continue"]}</button>
          </form>
          <noscript><p>#{w["noscript"]}</p></noscript>
          <p class="small">#{w["cookies"]}</p>#{contact_line}
        </main>
        </body>
        </html>
      HTML
    end
  end

  Page::WORDS = Data.load("words")
  Page::ESCAPES = {"&" => "&amp;", "<" => "&lt;", ">" => "&gt;", '"' => "&quot;", "'" => "&#x27;"}.freeze
  Page::NO_STORE = [["x-robots-tag", "noindex, nofollow"], ["cache-control", "max-age=0, no-cache, no-store, must-revalidate, private"],
                    ["vary", "Accept-Language, Cookie"]].freeze
end
