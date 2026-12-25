# frozen_string_literal: true

RSpec.describe Scraper do
  # Applications in the register, each as a list of lines
  let(:first_application) do
    [{ 31.4 => "9001.1/2026", 93.2 => "Example Applicant", 206.2 => "1 Example ST FAIRFIELD", 387 => "02/11/2026",
       579.5 => "Construction of an example ", 786.9 => " 50,000", },
     { 93.2 => "PTY LTD", 579.5 => "childcare centre" },]
  end
  let(:second_application) do
    [{ 31.4 => "9002.1/2026", 93.2 => "Example Applicant", 206.2 => "2 Example ST FAIRFIELD", 387 => "30/11/2026",
       786.9 => " 0", }]
  end
  let(:totals) { totals_for(2) }
  let(:pdf) { RegisterPdf.build([*first_application, *second_application, *totals]) }

  let(:registers) { fixture("registers.html") }
  let(:exhibition) { fixture("exhibition.html") }
  let(:notice) { fixture("notice.html") }
  let(:today) { Date.new(2026, 12, 24) }
  # What's in the database, by reference
  let(:saved) do
    rows = ScraperWiki.select("* from data order by council_reference")
    rows.to_h { |row| [row["council_reference"], row.compact] }
  rescue SqliteMagic::NoSuchTable
    {}
  end
  let(:requested) { [] }
  let(:submitted) { [] }

  before do
    allow(Date).to receive(:today).and_return(today)
    ScraperWiki.config = { db: ":memory:" }
    allow_any_instance_of(described_class).to receive(:sleep)
    allow_any_instance_of(Mechanize).to receive(:get) { |agent, url| respond(agent, url) }
    allow_any_instance_of(Mechanize).to receive(:submit) do |agent, form, _button|
      submitted << form["year"]
      html_page(agent, described_class::REGISTERS_URL, registers)
    end
  end

  # So that each example starts with an empty database
  after { ScraperWiki.close_sqlite }

  def fixture(name)
    File.read(File.join(__dir__, "fixtures", name))
  end

  def totals_for(count)
    [{ 31.4 => "Total Development Application", 205.4 => "Applications:", 266.5 => " #{count}" },
     { 31.4 => "GRAND TOTAL" },
     { 205.4 => "Applications:", 266.5 => " #{count}" },]
  end

  def html_page(agent, url, html)
    uri = URI(Mechanize::Util.uri_escape(url))
    Mechanize::Page.new(uri, { "content-type" => "text/html; charset=utf-8" }, html, 200, agent)
  end

  def respond(agent, url)
    requested << url
    case url
    when described_class::REGISTERS_URL then html_page(agent, url, registers)
    when /\.pdf\z/ then Mechanize::File.new(URI("https://example.org/"), {}, pdf, 200)
    when described_class::EXHIBITION_URL then html_page(agent, url, exhibition)
    else html_page(agent, url, notice)
    end
  end

  # Runs the scraper and returns its output
  def run
    output = StringIO.new
    $stdout = output
    described_class.run
    output.string
  ensure
    $stdout = STDOUT
  end

  describe "the monthly registers" do
    it "saves an application that isn't on exhibition" do
      exhibition.gsub!("DA 9001.1/2026", "DA 9009.1/2026")
      run
      expect(saved["DA 9001.1/2026"]).to eq(
        "council_reference" => "DA 9001.1/2026",
        "address" => "1 Example ST FAIRFIELD NSW",
        "description" => "Construction of an example childcare centre",
        "info_url" => described_class::REGISTER_INFO_URL,
        "date_received" => "2026-11-02",
        "date_scraped" => "2026-12-24"
      )
    end

    it "only fetches the received registers for the last two months" do
      run
      expect(requested.grep(/pdf/)).to eq(
        ["https://bpweb.fairfieldcity.nsw.gov.au/fccdas/public/2026/DAR_30112026_APP.pdf - DA's Received.pdf"]
      )
      expect(submitted).to be_empty
    end

    it "describes an application with no description as a development application" do
      run
      expect(saved["DA 9002.1/2026"]).to include(
        "description" => "Development Application", "date_received" => "2026-11-30"
      )
    end

    context "when an application continues on the next page" do
      let(:pdf) do
        RegisterPdf.build([*second_application, first_application.first], [first_application.last, *totals])
      end

      it "joins its description" do
        exhibition.gsub!("DA 9001.1/2026", "DA 9009.1/2026")
        run
        expect(saved["DA 9001.1/2026"]["description"]).to eq("Construction of an example childcare centre")
      end
    end

    context "when the number of applications doesn't match the total" do
      let(:totals) { totals_for(3) }

      it "stops" do
        expect { run }.to raise_error(RuntimeError, /Expected "3" applications but found 2/)
      end
    end

    context "when a column has moved" do
      let(:pdf) do
        headings = RegisterPdf::HEADINGS.invert.merge("Applicant." => 220).invert
        RegisterPdf.build([*first_application, *totals_for(1)], headings: headings)
      end

      it "stops, rather than risk saving an applicant's name" do
        expect { run }.to raise_error(RuntimeError, "Column headings not where expected on page 1")
        expect(saved).to be_empty
      end
    end

    context "when there are none for the last two months" do
      let(:today) { Date.new(2026, 7, 1) }

      it "stops" do
        expect { run }.to raise_error(RuntimeError, /No registers for the last two months/)
      end
    end

    context "when it's January" do
      let(:today) { Date.new(2027, 1, 5) }

      it "asks for last year's registers" do
        run
        expect(submitted).to eq(["2026"])
        expect(saved).to include("DA 9002.1/2026")
      end
    end
  end

  describe "the applications on exhibition" do
    it "adds to what the register has" do
      run
      expect(saved["DA 9001.1/2026"]).to eq(
        "council_reference" => "DA 9001.1/2026",
        "address" => "1 Example Street, FAIRFIELD NSW",
        "description" => "Demolition of existing structures and construction of an example childcare centre.",
        "info_url" => "https://www.fairfieldcity.nsw.gov.au/on-exhibition/" \
                      "DA-9001.12026-%E2%80%93-on-exhibition-to-16012027",
        "date_received" => "2026-11-02",
        "on_notice_from" => "2026-12-07",
        "on_notice_to" => "2027-01-16",
        "date_scraped" => "2026-12-24"
      )
    end

    it "keeps the register's description when the notice has none" do
      notice.sub!("Proposal:", "Other:")
      run
      expect(saved["DA 9001.1/2026"]["description"]).to eq("Construction of an example childcare centre")
    end

    it "leaves out letters of advice and keeps the council's reference for a review" do
      output = run
      expect(saved.keys).to eq(["DA 9001.1/2026", "DA 9002.1/2026", "Section 8.2 Review - DA 9003.1/2025"])
      expect(output).to include("processed 2 records, left out 1 letters of advice")
      expect(output).to end_with("Finished - saved 3 records\n")
    end

    it "leaves out a date it can't read, with a warning" do
      notice.sub!("7 December 2026", "Notice")
      output = run
      expect(saved["DA 9001.1/2026"]).not_to have_key("on_notice_from")
      expect(output).to include('Warning: DA 9001.1/2026 has an unreadable date "Notice"')
    end

    it "stops when the list is missing" do
      exhibition.sub!("oc-quick-list ", "")
      expect { run }.to raise_error(RuntimeError, /No list of applications found/)
    end
  end

  describe "a later run" do
    let(:register_without_first) { RegisterPdf.build([*second_application, *totals_for(1)]) }

    # The council takes a notice's page down once it closes
    it "keeps a closed notice's details, but links to the register" do
      run
      exhibition.gsub!("DA 9001.1/2026", "DA 9009.1/2026")
      run
      expect(saved["DA 9001.1/2026"]).to include(
        "address" => "1 Example Street, FAIRFIELD NSW",
        "description" => "Demolition of existing structures and construction of an example childcare centre.",
        "info_url" => described_class::REGISTER_INFO_URL,
        "on_notice_from" => "2026-12-07",
        "on_notice_to" => "2027-01-16"
      )
    end

    it "keeps the received date once the register is too old to read" do
      run
      pdf.replace(register_without_first)
      run
      expect(saved["DA 9001.1/2026"]).to include("date_received" => "2026-11-02", "on_notice_to" => "2027-01-16")
    end

    it "uses the register's description if the notice had none" do
      register = pdf.dup
      notice.sub!("Proposal:", "Other:")
      pdf.replace(register_without_first)
      run
      pdf.replace(register)
      run
      expect(saved["DA 9001.1/2026"]["description"]).to eq("Construction of an example childcare centre")
    end
  end

  describe "an application with no reference or address" do
    it "is skipped and counted" do
      exhibition.sub!("DA 9001.1/2026", "Notice")
      notice.sub!("Property Description:", "Property:")
      output = run
      expect(output).to include('Skipping bad application: no application number in "Notice – on exhibition')
      expect(output).to include("Skipping bad application: Section 8.2 Review - DA 9003.1/2025 has no address")
      expect(output).to end_with("Finished - saved 2 records, skipped 2 bad applications\n")
    end

    it "stops the run once there are more than 10 + 20% of the saved records" do
      exhibition.sub!("</ul>", "#{'<li><a href="/">Notice</a></li>' * 11}</ul>")
      expect { run }.to raise_error(RuntimeError, "Too many bad applications: skipped 11")
    end
  end

  it "never saves or prints an applicant" do
    output = run
    expect("#{output} #{saved}").not_to match(/applicant|pty/i)
  end

  describe "the Australian proxy" do
    around do |example|
      ENV["MORPH_AUSTRALIAN_PROXY"] = "http://morph:example@proxy.example.org:8888"
      example.run
    ensure
      ENV.delete("MORPH_AUSTRALIAN_PROXY")
    end

    it "is used when MORPH_AUSTRALIAN_PROXY is set, without printing it" do
      proxies = []
      allow_any_instance_of(Mechanize::HTTP::Agent).to receive(:set_proxy) { |_agent, proxy| proxies << proxy }
      output = run
      expect(output).to include("Using Australian proxy...")
      expect(output).not_to include("proxy.example.org")
      # Mechanize.new calls set_proxy(nil) itself, so the scraper's call is the last
      expect(proxies.last).to eq("http://morph:example@proxy.example.org:8888")
    end
  end
end
