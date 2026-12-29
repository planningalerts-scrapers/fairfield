@AGENTS.md

## How do I test

```
bundle exec rake
bundle exec rubocop scraper.rb spec Rakefile Gemfile
```

The specs don't use the network. This repository is public and the council's pages name applicants, so use made-up fixtures only, never saved pages, PDFs or VCR cassettes.

A live run, `bundle exec ruby scraper.rb`, reaches:

- `www.fairfieldcity.nsw.gov.au`
- `bpweb.fairfieldcity.nsw.gov.au`
