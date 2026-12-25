# Fairfield City Council scraper

This is a scraper that runs on [Morph](https://morph.io). To get started [see the documentation](https://morph.io/documentation).

It scrapes development applications for [Fairfield City Council](https://www.fairfieldcity.nsw.gov.au/) in NSW and feeds [PlanningAlerts](https://www.planningalerts.org.au/authorities/fairfield).

Issues with this authority are tracked in the shared issue tracker: [planningalerts-scrapers/issues#1304](https://github.com/planningalerts-scrapers/issues/issues/1304).

## How the site is structured

The council publishes two lists, and the scraper reads both. An application in both lists is saved once, with the address, description and link from its exhibition page and the received date from the register. The council takes an exhibition page down once it closes. After that, the scraper keeps the other details it saved, but links to the register page while the application is still in the registers it reads.

- **Monthly registers.** The [Development Application Register](https://www.fairfieldcity.nsw.gov.au/Planning-and-Building/Online-tracker-and-registers/Development-Application-Register) page shows <https://bpweb.fairfieldcity.nsw.gov.au/fccdas/> in an iframe. It links to a PDF of the applications received each month, published a few days after the month ends. So an application that isn't exhibited turns up here up to about five weeks after the council receives it.
  - The scraper reads the last two months. The page only lists the current year, so in January and February it submits the page's form to get last year's registers.
  - The PDF is a table with fixed column positions. The scraper stops if a column heading isn't where it expects, or if the number of applications doesn't match the total at the end.
  - The PDF leaves off the "DA" that the council uses elsewhere, so the scraper adds it: `196.1/2026` becomes `DA 196.1/2026`.
  - There's no page for each application, so `info_url` is the register page.
- **On exhibition.** The [Development Applications on Exhibition](https://www.fairfieldcity.nsw.gov.au/Planning-and-Building/Online-tracker-and-registers/Development-Applications-on-Exhibition) page links to a page for each application. It includes modifications (`MA`) and reviews (`Section 8.2 Review - DA ...`), which aren't in the registers. The scraper leaves out letters of advice (`LA`), which have been about public events rather than building work.

Both lists name applicants. The scraper must never save or print them.

## Running

```
bundle install
bundle exec ruby scraper.rb
```

To run the tests and style checks:

```
bundle exec rake
bundle exec rubocop scraper.rb spec Rakefile Gemfile
```

The tests use made-up pages in `spec/fixtures` and a made-up register PDF from `spec/register_pdf.rb`. They don't contact the council's site. A coverage summary is printed at the end, and the full report is written to `coverage/index.html`.

Environment variables:

- `MORPH_AUSTRALIAN_PROXY` - optional; when set (e.g. `http://morph:password@au.proxy.oaf.org.au:8888`) all requests go through the Australian proxy.

Expected output is a heading for each list, a `Storing <reference> - <address>` line for each application, a count per list and a final total, for example:

TODO: paste output from the first morph.io run

The total is usually between 50 and 100. The records are saved to `data.sqlite` in the working directory.

An application with no reference or address is skipped with a `Skipping bad application` line, and the total then also says how many were skipped. The run stops with an error once more than 10 + 20% of the saved count have been skipped. An application with no description in either list is described as "Development Application". A date that can't be read is left out with a warning.
