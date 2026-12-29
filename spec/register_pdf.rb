# frozen_string_literal: true

# Builds a small PDF laid out like the council's register, so that no real
# register, which names applicants, is needed as a fixture.
module RegisterPdf
  HEADINGS = {
    31.4 => "Document", 93.2 => "Applicant.", 211.9 => "Property Address.",
    387 => "Rec Date", 596.1 => "Development Type\\(1st\\)", 773.3 => "Est. Cost",
  }.freeze

  # Each page is a list of lines, and each line a hash of x position to text
  def self.build(*pages, headings: HEADINGS)
    page_ids = pages.each_index.map { |index| "#{4 + (index * 2)} 0 R" }.join(" ")
    objects = ["<< /Type /Catalog /Pages 2 0 R >>",
               "<< /Type /Pages /Count #{pages.size} /Kids [#{page_ids}] >>",
               "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",]
    pages.each_with_index do |lines, index|
      content = page_content([{ 333.9 => "Application Register - Received" }, headings, *lines])
      objects << "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 841 595] " \
                 "/Resources << /Font << /F1 3 0 R >> >> /Contents #{5 + (index * 2)} 0 R >>"
      objects << "<< /Length #{content.bytesize} >>\nstream\n#{content}\nendstream"
    end
    assemble(objects)
  end

  # Like the real one, the dates and the totals are up to 1 point off the line
  def self.page_content(lines)
    lines.each_with_index.flat_map do |line, index|
      line.map do |x, text|
        y = 460 - (index * 9.25) + { 387 => -0.9, 205.4 => 1.1 }.fetch(x, 0)
        "BT /F1 8 Tf #{x} #{y} Td (#{text}) Tj ET"
      end
    end.join("\n")
  end

  def self.assemble(objects)
    pdf = +"%PDF-1.4\n"
    offsets = objects.each_with_index.map do |object, index|
      offset = pdf.bytesize
      pdf << "#{index + 1} 0 obj\n#{object}\nendobj\n"
      offset
    end
    xref = pdf.bytesize
    pdf << "xref\n0 #{objects.size + 1}\n0000000000 65535 f \n"
    offsets.each { |offset| pdf << format("%010d 00000 n \n", offset) }
    pdf << "trailer\n<< /Size #{objects.size + 1} /Root 1 0 R >>\nstartxref\n#{xref}\n%%EOF\n"
  end
end
