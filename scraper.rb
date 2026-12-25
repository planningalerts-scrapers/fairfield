#!/usr/bin/env ruby
# frozen_string_literal: true

# Scrapes development applications for Fairfield City Council (NSW) from the
# two lists the council publishes:
#
# * the monthly "Development Applications Received" registers, one PDF a month,
#   published a few days after the month ends
# * the applications on exhibition, each with its own page
#
# Both lists name applicants. They must never be saved or printed.
#
# See https://github.com/planningalerts-scrapers/issues/issues/1304

require "bundler/setup"
Bundler.require

require "date"
require "mechanize"
require "pdf-reader"
require "scraperwiki"
require "stringio"

class Scraper
  COUNCIL_URL = "https://www.fairfieldcity.nsw.gov.au/Planning-and-Building/Online-tracker-and-registers"
  EXHIBITION_URL = "#{COUNCIL_URL}/Development-Applications-on-Exhibition".freeze
  # The public page for the registers, which shows REGISTERS_URL in an iframe
  REGISTER_INFO_URL = "#{COUNCIL_URL}/Development-Application-Register".freeze
  REGISTERS_URL = "https://bpweb.fairfieldcity.nsw.gov.au/fccdas/"

  # Where each column of the register PDF starts, and its heading
  PDF_COLUMNS = {
    reference: [0, "Document"],
    applicant: [90, "Applicant."],
    address: [205, "Property Address."],
    date_received: [386, "Rec Date"],
    description: [575, "Development Type(1st)"],
    cost: [750, "Est. Cost"],
  }.freeze
  # Text on the same line can be up to about 1 point higher or lower. Lines
  # are about 9 points apart.
  PDF_LINE_TOLERANCE = 3

  # For an application with no description in either list
  NO_DESCRIPTION = "Development Application"

  # An application missing something PlanningAlerts needs is skipped with a
  # warning, but the run stops once there are more than 10 + 20% of good ones
  class BadApplication < StandardError; end

  def self.run
    new.run
  end

  def initialize
    @agent = Mechanize.new
    if ENV["MORPH_AUSTRALIAN_PROXY"]
      # On morph.io set the environment variable MORPH_AUSTRALIAN_PROXY to
      # http://morph:password@au.proxy.oaf.org.au:8888 replacing password with
      # the real password.
      puts "Using Australian proxy..."
      @agent.agent.set_proxy(ENV["MORPH_AUSTRALIAN_PROXY"])
    end
    @references = Set.new
    @skipped = 0
  end

  def run
    puts "Running ruby #{RUBY_VERSION}"
    scrape_registers
    # Second, so its fuller details win for an application in both lists
    scrape_exhibition
    # Doesn't check which records are new, so reports them all as saved
    puts "", "Finished - saved #{@references.size} records" \
             "#{", skipped #{@skipped} bad applications" if @skipped.positive?}"
  end

  private

  # The registers for the last two months. Last month's isn't published until
  # a few days into this month.
  def scrape_registers
    months = [Date.today << 2, Date.today << 1]
    registers = months.map(&:year).uniq.flat_map { |year| registers_received(year) }
    registers.select! { |date, _url| months.any? { |month| [month.year, month.month] == [date.year, date.month] } }
    raise "No registers for the last two months at #{REGISTERS_URL}" if registers.empty?

    registers.sort.each { |date, url| scrape_register(date.strftime("%B %Y"), url) }
  end

  # The date and URL of each "received" register for a year. The page starts
  # with the current year. Others, needed in January and February, are only
  # available by submitting its form.
  def registers_received(year)
    page = get(REGISTERS_URL)
    unless year == Date.today.year
      form = page.forms.first
      form["year"] = year.to_s
      page = form.submit(form.button_with(name: "findBtn"))
    end
    rows = page.search("tr").select { |row| row.text.include?("Development Applications Received") }
    rows.map { |row| [Date.strptime(row.at("td").text, "%d/%m/%Y"), REGISTERS_URL + row.at("a")["href"]] }
  end

  def scrape_register(month, url)
    puts "", "Scraping applications received in #{month}..."
    reader = PDF::Reader.new(StringIO.new(get(url).body))
    rows = register_rows(reader)
    expected = reader.pages.last.text[/GRAND TOTAL.*?Applications:\s+(\d+)/m, 1]
    raise "Expected #{expected.inspect} applications but found #{rows.size} at #{url}" if rows.size != expected.to_i

    rows.each { |row| save { register_record(row) } }
    puts "Finished #{month} - processed #{rows.size} records"
  end

  # Text in the reference column starts a new row. A row's other lines follow
  # it, on to the next page if need be.
  def register_rows(reader)
    rows = []
    reader.pages.flat_map { |page| table_lines(page) }.each do |line|
      rows << Hash.new("") if line.key?(:reference)
      line.each { |column, text| rows.last[column] += " #{text}" }
    end
    # Leaves out the totals at the end
    rows.select { |row| clean(row[:reference]).match?(%r{\A\d+\.\d+/\d{4}\z}) }
  end

  # The lines below the table's headings, from the top, each as a hash of
  # column to text
  def table_lines(page)
    characters = page.runs(merge: false).sort_by { |char| -char.origin.y }
    lines = characters.slice_when { |char, below| char.origin.y - below.origin.y > PDF_LINE_TOLERANCE }.map do |line|
      columns = line.sort_by { |char| char.origin.x }.group_by { |char| column_at(char.origin.x) }
      columns.transform_values { |chars| chars.map(&:text).join.strip }.reject { |_column, text| text.empty? }
    end
    # Checks every column, so that applicants can't end up in another one
    headings = lines.index(PDF_COLUMNS.transform_values(&:last))
    raise "Column headings not where expected on page #{page.number}" unless headings

    lines.drop(headings + 1)
  end

  def column_at(x_position)
    PDF_COLUMNS.keys.reverse.find { |column| x_position >= PDF_COLUMNS[column].first }
  end

  # The register only has development applications, and leaves off the "DA"
  # that the council uses everywhere else
  def register_record(row)
    reference = "DA #{clean(row[:reference])}"
    {
      "council_reference" => reference,
      "address" => clean(row[:address]),
      "description" => clean(row[:description]),
      "info_url" => REGISTER_INFO_URL,
      "date_received" => parse_date(reference, row[:date_received]),
    }
  end

  def scrape_exhibition
    puts "", "Scraping applications on exhibition..."
    list = get(EXHIBITION_URL).at("div.oc-quick-list")
    raise "No list of applications found at #{EXHIBITION_URL}" unless list

    # Letters of advice (LA) are about events, not building work
    advice, links = list.search("a").partition { |link| clean(link.text).start_with?("LA ") }
    links.each { |link| save { exhibition_record(link) } }
    puts "Finished exhibition - processed #{links.size} records, left out #{advice.size} letters of advice"
  end

  # The link's text is like "DA 9001.1/2026 – on exhibition to 03/11/2026"
  def exhibition_record(link)
    title = clean(link.text)
    reference, on_notice_to = title.split(/ [–-] on exhibition to /i)
    raise BadApplication, "no application number in #{title.inspect}" unless reference.to_s.match?(%r{\d+\.\d+/\d{4}\z})

    page = get(link["href"])
    paragraphs = page.search(".body-content p").map { |paragraph| clean(paragraph.text) }
    {
      "council_reference" => reference,
      "address" => exhibition_address(labelled(paragraphs, "Property Description:")),
      "description" => labelled(paragraphs, "Proposal:"),
      "info_url" => page.uri.to_s,
      # The page starts with the date of the letter to neighbours
      "on_notice_from" => parse_date(reference, paragraphs.first),
      "on_notice_to" => parse_date(reference, on_notice_to),
    }
  end

  def labelled(paragraphs, label)
    paragraphs.find { |text| text.start_with?(label) }.to_s.delete_prefix(label).strip
  end

  # Takes the lots off "Lot: 1 DP: 2345, Lot: 2 SP: 678, No. 9 Example Street FAIRFIELD"
  def exhibition_address(property)
    property.sub(/\A(Lot:.*?[DS]P:\s*\d+[,\s]*)+/, "").sub(/\ANo\.\s*/, "")
  end

  # Leaves the date out, with a warning, when it can't be read
  def parse_date(reference, text)
    Date.parse(text.to_s).to_s
  rescue Date::Error
    puts "Warning: #{reference} has an unreadable date #{text.inspect}"
    nil
  end

  # Collapses whitespace, including non-breaking spaces
  def clean(text)
    text.gsub(/[[:space:]]+/, " ").strip
  end

  def get(url)
    sleep 1
    @agent.get(url)
  end

  # Saves the record the block returns, or skips and counts a bad one
  def save
    record = yield.compact
    reference = record["council_reference"]
    raise BadApplication, "#{reference} has no address" if record["address"].empty?

    record["address"] += " NSW"
    record["date_scraped"] = Date.today.to_s
    puts "Storing #{reference} - #{record['address']}"
    ScraperWiki.save_sqlite(["council_reference"], add_to_saved(record))
    @references << reference
  rescue BadApplication => e
    @skipped += 1
    puts "Skipping bad application: #{e.message}"
    raise "Too many bad applications: skipped #{@skipped}" if @skipped > 10 + (@references.size / 5.0)
  end

  # Saving replaces the whole record, so this keeps what the other list gave,
  # in this run or an earlier one
  def add_to_saved(record)
    saved, record = [saved_record(record["council_reference"]), record].map do |details|
      details.reject { |_field, value| ["", NO_DESCRIPTION].include?(value) }
    end
    merged = saved.merge(record)
    # A notice's address and description are fuller than the register's. Its
    # page is taken down once it closes, so info_url does go back to the register.
    from_register = record["info_url"] == REGISTER_INFO_URL
    merged.merge!(saved.slice("address", "description")) if from_register && saved.key?("on_notice_to")
    { "description" => NO_DESCRIPTION }.merge(merged)
  end

  def saved_record(reference)
    ScraperWiki.select("* from data where council_reference = ?", [reference]).first.to_h.compact
  rescue SqliteMagic::NoSuchTable
    {}
  end
end

# :nocov:
Scraper.run if __FILE__ == $PROGRAM_NAME
# :nocov:
