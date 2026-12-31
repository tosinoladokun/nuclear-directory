# The files that describe a dataset release (#254): README, the data
# dictionary, CITATION.cff and .zenodo.json for citing it, the licence
# notice and the changelog. Written from Export::TABLES and docs/DATA.md's
# rules, so they never describe a column the files don't have.
#
# The concept DOI and the author's ORCID come from the environment
# (DATASET_CONCEPT_DOI, DATASET_AUTHOR_ORCID) once they exist; until then
# the files say the DOI comes with the Zenodo archive and leave ORCID out.
module Dataset
  class Docs
    Export = Dataset::Export
    KEYWORDS = [ "nuclear energy", "nuclear industry", "supply chain", "United States", "nuclear power plants", "companies" ].freeze

    # What each link type means (docs/DATA.md, section 2).
    RELATIONSHIP_TYPES = {
      "operates" => "Company to facility. Runs it day to day; for a power reactor, holds the NRC operating license",
      "owns" => "Company to facility. Holds an ownership share; ownership_pct only when the source states it",
      "vendor_for" => "Company to facility. Designed or supplies the reactor",
      "offtakes_from" => "Company to facility. Has agreed to buy the plant's power",
      "supplies" => "Company to company. Provides fuel, equipment or services under a stated agreement",
      "invests_in" => "Company to company. Takes equity",
      "funds" => "Company to company. Grants, awards or cost-shared programs",
      "offtake_with" => "Company to company. Has agreed to buy power from the company's fleet, not one plant",
      "subsidiary_of" => "Company to company. Points from the child to its parent",
      "co_owns" => "Company to company. Holds part of a joint venture. Points from each owner to the venture"
    }.freeze

    # What each crawled source is, for the README's method (only those in the release).
    CRAWLED = {
      "nrc_reactor_list" => "NRC's list of power reactors",
      "nrc_power_status" => "NRC's daily power reactor status reports",
      "nrc_decommissioning" => "NRC's list of reactors being decommissioned",
      "eia_generators" => "EIA's monthly generator inventory (EIA-860M)",
      "eia_plants" => "EIA's annual plant file (EIA-860)",
      "eia_owners" => "EIA's annual generator ownership (EIA-860, Schedules 3 and 4)",
      "usaspending_doe_awards" => "DOE awards on USAspending.gov",
      "nrc_reactor_vendors" => "NRC's pages for each operating reactor (its vendor)",
      "nrc_research_reactors" => "NRC's list of research and test reactors",
      "nrc_fuel_cycle" => "NRC's fuel cycle facility pages",
      "nrc_uranium_recovery" => "NRC's uranium recovery sites",
      "nrc_vendor_inspections" => "NRC's lists of the suppliers it has inspected",
      "federal_register_nrc" => "NRC notices in the Federal Register",
      "sec_form_d" => "SEC Form D filings",
      "doe_programs" => "DOE program pages",
      "doe_isotope_sites" => "DOE Isotope Program sites"
    }.freeze

    # What each table holds, for the README's list of files.
    HOLDS = {
      "companies" => "One row per company, by brand",
      "facilities" => "Sites (power plants, fuel plants, test reactors, mines, fusion plants) and the reactor units under them",
      "relationships" => "Links between two companies, and companies' roles at facilities",
      "deal_terms" => "The terms of a deal: a power deal's MW, form and status, an award's or loan's amount, a funding round",
      "licensing_stages" => "Each stage a reactor project or design has reached with the NRC, dated, from NRC records",
      "sources" => "The public documents the facts come from",
      "evidence" => "Which source states each fact"
    }.freeze

    def initialize(version:, released_on:, counts:, manifest:, previous:, crawled: [], held_back: [])
      @held_back = held_back
      @crawled = CRAWLED.select { |kind, _| crawled.include?(kind) }.values
      @version = version
      @released_on = released_on
      @counts = counts
      @manifest = manifest
      @previous = previous
    end

    def readme
      <<~MD
        # #{Export::TITLE}

        We release a new dataset every month. It has the companies and facilities in the US nuclear industry and how they all connect, with a public source for each fact. You can also look everything up on [Nuclear Directory](#{Export::SITE}).

        **Download:** #{download_line}

        Version #{@version}, released #{@released_on.iso8601}. #{doi_line}

        ## Files

        Every table comes as CSV and JSON. In CSV, lists (aliases, buckets, roles, technologies) are joined with "#{Export::LIST_SEPARATOR}"; in JSON they're arrays. The [data dictionary](DATA-DICTIONARY.md) explains every column.

        | Table | Rows | What it has |
        |---|---|---|
        #{@counts.map { |table, count| "| `#{table}` | #{count} | #{HOLDS.fetch(table)} |" }.join("\n")}

        Other files: `DATA-DICTIONARY.md`, `CITATION.cff`, `LICENSE`, `CHANGELOG.md` and `manifest.json`.

        ## Fields

        | Table | Columns |
        |---|---|
        #{tables.map { |table, columns| "| `#{table}` | #{columns.keys.map { |column| "`#{column}`" }.join(", ")} |" }.join("\n")}

        ### How the tables join

        #{joins.join("\n")}

        ## How it's collected

        1. Crawlers read public records: #{@crawled.any? ? @crawled.to_sentence : "none in this release"}.
        2. We research the rest from companies' own pages, press releases, SEC filings and agency pages.
        3. AI models read pages and suggest facts, and a second model checks each suggestion against the passage it came from. #{Export::AUTHOR[:given]} #{Export::AUTHOR[:family]} is the editor of record.

        ## How it's checked

        - Every fact has a public source and a quote that says it. A fact without one isn't published.
        - A person approves every fact before it's published, and a crawler never overwrites that decision.
        - Official records come first (NRC, EIA, DOE, SEC), then the company itself, then named reporting. Other directories can give a lead, but they're never cited. Power deals, investments and awards need an official record or the parties' own statement.
        - Crawlers read their sources again on a schedule. If a source changes a fact or drops it, the fact goes back to a person.
        - The full rules are in the [data standard](https://github.com/tosinoladokun/nuclear-directory/blob/main/docs/DATA.md).

        ## Limits

        - The data covers the US nuclear industry only, including some companies based abroad. Some companies and facilities are still missing.
        - If a value is blank, it isn't confirmed or it doesn't apply. Blanks are never filled with a guess.
        - Capacity is net summer capacity in MW, from EIA, for reactor units. A site's capacity is the sum of its operating units.
        - Buckets come from each company's sourced categories and links, so a company can be in several. Count companies, not the sum of buckets.
        - Quotes aren't included, because they're other publishers' text. Each fact's page on #{Export::SITE.delete_prefix("https://")} shows its quote, and the `sources` table links to every document.
        - Slugs are stable keys, but a merged or renamed company can change slug. The website redirects the old one; the dataset doesn't list old slugs, so check the changelog when joining two releases.
        - The data is a snapshot from the release date. The website changes daily.

        ## How to cite

        Cite the DOI that covers all versions. Say which version you used and when you downloaded it.

        **Reference list (APA style):**

        > #{citation_line}

        **BibTeX:**

        ```
        #{bibtex}
        ```

        **In running text:** "#{Export::PUBLISHER} (#{Export::AUTHOR[:family]}, #{@released_on.year})", linking the DOI.

        **One fact from the website:** name the company or plant page and the date you read it. Each page shows the source document behind every fact. For a single fact, it's better to cite that document than to cite us.

        ## Licence

        #{Export::LICENSE[:name]} ([#{Export::LICENSE[:id]}](#{Export::LICENSE[:url]})). You may share and adapt the data, including commercially, as long as you credit it (see How to cite), link the licence and say whether you made changes. #{Export::LICENSE_SCOPE}

        ## Corrections

        Found something wrong or missing? Report it from the company or plant page on #{Export::SITE.delete_prefix("https://")}, with a link to a public source.
      MD
    end

    def dictionary
      tables = self.tables.map do |table, columns|
        rows = columns.map { |column, about| "| `#{column}` | #{about} |" }.join("\n")
        "## #{table}\n\n| Column | Holds |\n|---|---|\n#{rows}\n"
      end
      <<~MD
        # Data dictionary

        This explains every column in #{Export::TITLE}, version #{@version}. Dates are ISO 8601 (`2026-10-09`). Values follow the [data standard](https://github.com/tosinoladokun/nuclear-directory/blob/main/docs/DATA.md).

        #{tables.join("\n")}
        ## Relationship types

        | Type | Means |
        |---|---|
        #{RELATIONSHIP_TYPES.map { |type, about| "| `#{type}` | #{about} |" }.join("\n")}

        ## Buckets

        | Bucket | Name |
        |---|---|
        #{Category.buckets.map { |category| "| `#{category.key}` | #{category.name} |" }.join("\n")}

        ## Roles

        | Role | Name |
        |---|---|
        #{Role.order(:key).map { |role| "| `#{role.key}` | #{role.name} |" }.join("\n")}

        ## Document types

        | Type | Means |
        |---|---|
        #{Export::DOCUMENT_TYPES.map { |type, about| "| `#{type}` | #{about} |" }.join("\n")}
      MD
    end

    def citation
      author = { "family-names" => Export::AUTHOR[:family], "given-names" => Export::AUTHOR[:given], "orcid" => orcid_url }.compact
      {
        "cff-version" => "1.2.0",
        "message" => "If you use this dataset, please cite it as below.",
        "type" => "dataset",
        "title" => Export::TITLE,
        "version" => @version,
        "date-released" => @released_on.iso8601,
        "authors" => [ author ],
        "license" => Export::LICENSE[:id],
        "url" => Export::SITE,
        "keywords" => KEYWORDS,
        "doi" => concept_doi,
        "preferred-citation" => {
          "type" => "data", "title" => Export::TITLE, "authors" => [ author.dup ], "publisher" => { "name" => Export::PUBLISHER },
          "year" => @released_on.year, "doi" => concept_doi, "url" => (concept_doi ? "https://doi.org/#{concept_doi}" : Export::SITE)
        }.compact
      }.compact.to_yaml.delete_prefix("---\n")
    end

    def zenodo
      creator = { "name" => "#{Export::AUTHOR[:family]}, #{Export::AUTHOR[:given]}", "orcid" => orcid }.compact
      JSON.pretty_generate({
        "title" => Export::TITLE, "upload_type" => "dataset", "version" => @version, "publication_date" => @released_on.iso8601,
        "description" => "We release a new dataset every month. It has the companies and facilities in the US nuclear industry and how they " \
          "all connect, with a public source for each fact. You can also look everything up on #{Export::SITE}. #{Export::LICENSE_SCOPE}",
        "creators" => [ creator ], "license" => Export::LICENSE[:id].downcase, "access_right" => "open", "keywords" => KEYWORDS
      })
    end

    def license
      <<~TXT
        #{Export::TITLE}
        Copyright #{@released_on.year} #{Export::AUTHOR[:given]} #{Export::AUTHOR[:family]}

        Licensed under the #{Export::LICENSE[:name]} licence (#{Export::LICENSE[:id]}).
        Summary: #{Export::LICENSE[:url]}
        Legal code: #{Export::LICENSE[:legalcode]}

        You may share and adapt this data for any purpose, including commercially, if you give appropriate credit, link the licence and say whether you made changes.

        #{Export::LICENSE_SCOPE}

        Facts themselves aren't subject to copyright. The licence covers this compilation: its selection, structure and descriptions.
      TXT
    end

    def changelog
      before = @previous&.dig("manifest")
      lines = [ "## #{@version} (#{@released_on.iso8601})", "" ]
      lines << "| Table | Rows | Added | Removed |" << "|---|---|---|---|"
      @counts.each do |table, count|
        old = before ? before.dig("keys", table).to_a : []
        new = @manifest.dig("keys", table)
        lines << "| `#{table}` | #{count} | #{before ? (new - old).size : count} | #{before ? (old - new).size : 0} |"
      end
      lines << "" << (before ? "Compared with #{before["version"]}." : "First release.")
      lines << "" << "Held back from this release: #{@held_back.map { |table| "`#{table}`" }.to_sentence}." if @held_back.any?
      if before
        %w[companies facilities].each do |table|
          old, new = before.dig("keys", table).to_a, @manifest.dig("keys", table)
          lines << "" << "- New #{table}: #{(new - old).join(', ')}" if (new - old).any?
          lines << "" << "- Removed #{table}: #{(old - new).join(', ')}" if (old - new).any?
        end
      end
      earlier = @previous&.dig("changelog").to_s.sub(/\A# Changelog\s*/, "").strip
      [ "# Changelog", "", *lines, *("\n#{earlier}" if earlier.present?) ].join("\n") + "\n"
    end

    private
      def tables = Export::TABLES.slice(*@counts.keys)

      def joins
        facts = %w[companies facilities relationships deal_terms licensing_stages] & @counts.keys
        [
          "- `facilities.site_slug` is the `slug` of a unit's site.",
          "- `relationships.from_slug` is a company `slug`. `relationships.to_slug` is a `slug` in `companies` or `facilities`, as `to_table` says.",
          ("- `deal_terms.attached_key` is a `relationships.id`, or a company `slug` for a company's own funding round, as `attached_to` says." if @counts.key?("deal_terms")),
          ("- `licensing_stages.facility_slug` is a facility `slug`; `company_slug` is a company `slug` (a design approval)." if @counts.key?("licensing_stages")),
          "- `evidence.fact_table` and `evidence.fact_key` point at a row in #{facts.map { |table| "`#{table}`" }.to_sentence(two_words_connector: " or ", last_word_connector: " or ")}, " \
            "and `evidence.source_id` is a `sources.id`. For a company's category or technology, `fact_part` says which one (`role:<key>` or `technology:<key>`)."
        ].compact
      end

      def concept_doi = ENV["DATASET_CONCEPT_DOI"].presence
      def orcid = ENV["DATASET_AUTHOR_ORCID"].presence
      def orcid_url = orcid && "https://orcid.org/#{orcid}"

      def doi_line
        concept_doi ? "DOI: [#{concept_doi}](https://doi.org/#{concept_doi}) (all versions)." : "Each release is archived on Zenodo, which gives it a DOI."
      end

      # Each table's CSV and JSON at this release's tag, as latest.json links them.
      def download_line
        base = "https://raw.githubusercontent.com/#{Export::DATA_REPO}/v#{@version}"
        @counts.keys.map { |table| "#{table} [CSV](#{base}/#{table}.csv) | [JSON](#{base}/#{table}.json)" }.join(" · ")
      end

      def bibtex
        url = concept_doi ? "https://doi.org/#{concept_doi}" : Export::SITE
        [ "@misc{#{Export::AUTHOR[:family].downcase}_nuclear_directory,", "  author    = {#{Export::AUTHOR[:family]}, #{Export::AUTHOR[:given]}},",
          "  title     = {#{Export::TITLE}},", "  year      = {#{@released_on.year}},", "  version   = {#{@version}},",
          "  publisher = {#{Export::PUBLISHER}},", "  note      = {Data set},", "  url       = {#{url}}", "}" ].join("\n")
      end

      def citation_line
        doi = concept_doi ? "https://doi.org/#{concept_doi}" : "DOI from Zenodo"
        "#{Export::AUTHOR[:family]}, #{Export::AUTHOR[:given][0]}. (#{@released_on.year}). *#{Export::TITLE}* (Version #{@version}) [Data set]. " \
          "#{Export::PUBLISHER}. #{doi}. Add the date you downloaded it."
      end
  end
end
