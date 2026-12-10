require "spec_helper"
require "json"
require "pathname"
require "json_schemer"

# Tests for rate_unit and its companion fields on the negotiated price object,
# the rate_unit on payment provision methods, and the two README rules that
# JSON Schema cannot express (two prices for one code; tier order and overlap).
describe "in network schema: rate units" do
  let(:schema_path) { Pathname.new("../schemas/in-network-rates/in-network-rates.json") }
  let(:schemer) { JSONSchemer.schema(schema_path) }
  let(:example_path) { "../examples/in-network-rates/in-network-rates-rate-units-sample.json" }
  let(:base) { JSON.parse(File.read(example_path)) }
  let(:items) { base["in_network"].each_with_index.to_h { |item, i| [item["billing_code"], i] } }
  let(:c1776) { [{ "billing_code_type" => "HCPCS", "billing_code_type_version" => "2027", "billing_code" => "C1776" }] }

  # A fresh deep copy of the example, changed by the block.
  def doc_with
    doc = JSON.parse(JSON.generate(base))
    yield doc
    doc
  end

  def item(doc, code)
    doc["in_network"][items[code]]
  end

  def price(doc, code, idx = 0)
    item(doc, code)["negotiated_rates"][0]["negotiated_prices"][idx]
  end

  def add_price(doc, code, changes)
    prices = item(doc, code)["negotiated_rates"][0]["negotiated_prices"]
    prices << JSON.parse(JSON.generate(prices[0])).merge(changes)
  end

  def provision(doc, id = 0)
    doc["payment_provisions"][id]
  end

  def provision_method(doc, id = 0)
    provision(doc, id)["method"]
  end

  def price_key(p)
    pos = p["service_code_set_id"] || (p["service_code"] || []).sort
    [p["negotiated_type"], p["rate_unit"], p["billing_class"], p["setting"], pos,
     (p["billing_code_modifiers"] || []).sort, p["unit_range"], p["expiration_date"]]
  end

  # README rule: prices for one code that match on every key field for a shared
  # provider group must each say, in additional_information, when they apply.
  def two_rate_gaps(doc)
    doc["in_network"].select do |it|
      groups = Hash.new { |h, k| h[k] = [] }
      it["negotiated_rates"].each do |nr|
        nr["provider_references"].each do |prov|
          nr["negotiated_prices"].each { |p| groups[[prov, price_key(p)]] << p }
        end
      end
      groups.values.any? { |ps| ps.size > 1 && !ps.all? { |p| p["additional_information"].to_s.strip != "" } }
    end.map { |it| it["billing_code"] }.uniq.sort
  end

  # README rule: a unit_range ends no earlier than it starts, and tiers for one
  # code do not overlap.
  def tier_gaps(doc)
    doc["in_network"].select do |it|
      it["negotiated_rates"].any? do |nr|
        ranged = nr["negotiated_prices"].select { |p| p["unit_range"] }
        inverted = ranged.any? { |p| r = p["unit_range"]; r["end"] && r["end"] < r["start"] }
        overlap = ranged.group_by { |p| price_key(p.merge("unit_range" => nil)) }.values.any? do |ps|
          spans = ps.map { |p| [p["unit_range"]["start"], p["unit_range"]["end"] || Float::INFINITY] }.sort
          spans.each_cons(2).any? { |(_, e1), (s2, _)| s2 <= e1 }
        end
        inverted || overlap
      end
    end.map { |it| it["billing_code"] }.uniq.sort
  end

  def accepts(doc)
    expect(schemer.validate(doc).map { |e| "#{e['data_pointer']}: #{e['type']}" }).to eq([])
  end

  def rejects(doc)
    expect(schemer.valid?(doc)).to be_falsey
  end

  describe "examples" do
    it("validates the rate units example") { accepts(base) }

    it "validates every example file" do
      Dir.glob("../examples/in-network-rates/*.json").each do |f|
        expect(schemer.valid?(JSON.parse(File.read(f)))).to be_truthy, "#{File.basename(f)} is not valid"
      end
    end
  end

  describe "rate_unit" do
    it("rejects a price without rate_unit") { rejects(doc_with { |d| price(d, "99213").delete("rate_unit") }) }
    it("rejects an unknown rate_unit") { rejects(doc_with { |d| price(d, "99213")["rate_unit"] = "per_vial" }) }
    it("rejects per diem as a negotiated_type") { rejects(doc_with { |d| price(d, "885")["negotiated_type"] = "per diem" }) }
  end

  describe "percentage" do
    it "accepts a percentage per stay on an inpatient rate" do
      accepts(doc_with { |d| p = price(d, "885"); p.delete("unit_range"); p.merge!("rate_unit" => "stay", "negotiated_type" => "percentage", "negotiated_rate" => 60) })
    end
    it("rejects a percentage with billing_unit") { rejects(doc_with { |d| price(d, "97116")["rate_unit"] = "billing_unit" }) }
    it("rejects a percentage with conversion_factor") { rejects(doc_with { |d| price(d, "97116").merge!("rate_unit" => "conversion_factor", "relative_value_scale" => "rbrvs") }) }
    it("rejects a percentage with quantity") { rejects(doc_with { |d| price(d, "97116").merge!("rate_unit" => "quantity", "unit_quantity" => 1, "unit_of_measure" => "each") }) }
    it("rejects a percentage episode") { rejects(doc_with { |d| price(d, "TKR90").merge!("negotiated_type" => "percentage", "negotiated_rate" => 40) }) }
  end

  describe "quantity and time" do
    it("accepts time over a 30-day period") { accepts(doc_with { |d| price(d, "G0156").merge!("unit_quantity" => 30, "unit_of_measure" => "day") }) }
    it("accepts time of two days") { accepts(doc_with { |d| price(d, "G0156").merge!("unit_quantity" => 2, "unit_of_measure" => "day") }) }
    it("accepts time per week") { accepts(doc_with { |d| price(d, "G0156").merge!("unit_quantity" => 1, "unit_of_measure" => "week") }) }
    it("accepts quantity per square centimeter") { accepts(doc_with { |d| price(d, "J9271").merge!("unit_quantity" => 1, "unit_of_measure" => "cm2") }) }
    it("accepts quantity per millicurie") { accepts(doc_with { |d| price(d, "J9271").merge!("unit_quantity" => 1, "unit_of_measure" => "mci") }) }
    it("rejects quantity without unit_quantity") { rejects(doc_with { |d| price(d, "J9271").delete("unit_quantity") }) }
    it("rejects quantity without unit_of_measure") { rejects(doc_with { |d| price(d, "J9271").delete("unit_of_measure") }) }
    it("rejects quantity in a time measure") { rejects(doc_with { |d| price(d, "J9271")["unit_of_measure"] = "minute" }) }
    it("rejects time in an amount measure") { rejects(doc_with { |d| price(d, "G0156")["unit_of_measure"] = "mg" }) }
    it("rejects time without unit_quantity") { rejects(doc_with { |d| price(d, "G0156").delete("unit_quantity") }) }
    it("rejects time of exactly one day (use rate_unit day)") { rejects(doc_with { |d| price(d, "G0156").merge!("unit_quantity" => 1, "unit_of_measure" => "day") }) }
    it("rejects time of 24 hours") { rejects(doc_with { |d| price(d, "G0156").merge!("unit_quantity" => 24, "unit_of_measure" => "hour") }) }
    it("rejects time of 1440 minutes") { rejects(doc_with { |d| price(d, "G0156").merge!("unit_quantity" => 1440, "unit_of_measure" => "minute") }) }
    it("rejects a unit_quantity of zero") { rejects(doc_with { |d| price(d, "J9271")["unit_quantity"] = 0 }) }
    it("rejects an unknown unit_of_measure (cc)") { rejects(doc_with { |d| price(d, "J9271")["unit_of_measure"] = "cc" }) }
    it("rejects an unknown unit_of_measure (sq_in)") { rejects(doc_with { |d| price(d, "J9271")["unit_of_measure"] = "sq_in" }) }
    it("rejects unit_quantity alone on a billing_unit rate") { rejects(doc_with { |d| price(d, "97110")["unit_quantity"] = 15 }) }
    it("rejects unit_of_measure alone on a billing_unit rate") { rejects(doc_with { |d| price(d, "97110")["unit_of_measure"] = "minute" }) }
  end

  describe "conversion_factor" do
    it("accepts the rbrvs scale without a time unit") { accepts(doc_with { |d| price(d, "99213").merge!("rate_unit" => "conversion_factor", "relative_value_scale" => "rbrvs") }) }
    it("accepts cms_anesthesia with an hour time unit") { accepts(doc_with { |d| price(d, "00813").merge!("unit_quantity" => 1, "unit_of_measure" => "hour") }) }
    it "accepts a plan scale described in additional_information" do
      accepts(doc_with { |d| price(d, "99213").merge!("rate_unit" => "conversion_factor", "relative_value_scale" => "plan", "additional_information" => "Plan RVU schedule 2027, published at example.com/rvu") })
    end
    it("rejects a conversion_factor without relative_value_scale") { rejects(doc_with { |d| price(d, "00812").delete("relative_value_scale") }) }
    it("rejects an asa conversion factor without a time unit") { rejects(doc_with { |d| p = price(d, "00812"); p.delete("unit_quantity"); p.delete("unit_of_measure") }) }
    it("rejects an asa time unit in an amount measure") { rejects(doc_with { |d| price(d, "00812")["unit_of_measure"] = "ml" }) }
    it("rejects an asa conversion factor in months") { rejects(doc_with { |d| price(d, "00812").merge!("unit_quantity" => 1, "unit_of_measure" => "month") }) }
    it("rejects cms_anesthesia without a time unit") { rejects(doc_with { |d| p = price(d, "00813"); p.delete("unit_quantity"); p.delete("unit_of_measure") }) }
    it("rejects an rbrvs conversion factor with a time unit") { rejects(doc_with { |d| price(d, "00812")["relative_value_scale"] = "rbrvs" }) }
    it("rejects an MS-DRG scale with a time unit") { rejects(doc_with { |d| price(d, "470").merge!("unit_quantity" => 15, "unit_of_measure" => "minute") }) }
    it("rejects an MS-DRG scale on a CPT item") { rejects(doc_with { |d| price(d, "99213").merge!("rate_unit" => "conversion_factor", "relative_value_scale" => "MS-DRG") }) }
    it("rejects an APR-DRG scale on an MS-DRG item") { rejects(doc_with { |d| price(d, "470")["relative_value_scale"] = "APR-DRG" }) }
    it("rejects a plan scale without additional_information") { rejects(doc_with { |d| price(d, "99213").merge!("rate_unit" => "conversion_factor", "relative_value_scale" => "plan") }) }
    it("rejects an unknown relative_value_scale (apg)") { rejects(doc_with { |d| price(d, "470")["relative_value_scale"] = "apg" }) }
    it("rejects the spelling ms_drg") { rejects(doc_with { |d| price(d, "470")["relative_value_scale"] = "ms_drg" }) }
    it("rejects relative_value_scale on a service rate") { rejects(doc_with { |d| price(d, "99213")["relative_value_scale"] = "rbrvs" }) }
  end

  describe "setting, encounter, stay and exclusions" do
    it("rejects a stay on an outpatient rate") { rejects(doc_with { |d| price(d, "322")["setting"] = "outpatient" }) }
    it("rejects a stay with setting both") { rejects(doc_with { |d| price(d, "322")["setting"] = "both" }) }
    it("rejects an encounter on an inpatient rate") { rejects(doc_with { |d| price(d, "99283")["setting"] = "inpatient" }) }
    it("rejects an encounter with setting both") { rejects(doc_with { |d| price(d, "99283")["setting"] = "both" }) }
    it("accepts excluded_codes on a stay") { accepts(doc_with { |d| price(d, "322")["excluded_codes"] = c1776 }) }
    it("accepts excluded_codes on an episode") { accepts(doc_with { |d| price(d, "TKR90")["excluded_codes"] = c1776 }) }
    it("rejects excluded_codes on a service rate") { rejects(doc_with { |d| price(d, "99213")["excluded_codes"] = c1776 }) }
    it("rejects empty excluded_codes") { rejects(doc_with { |d| price(d, "27130")["excluded_codes"] = [] }) }
    it("rejects a description on an excluded code") { rejects(doc_with { |d| price(d, "27130")["excluded_codes"] = [c1776[0].merge("description" => "Implant")] }) }
  end

  describe "unit_range" do
    it("accepts a unit_range on a billing_unit rate") { accepts(doc_with { |d| price(d, "97110")["unit_range"] = { "start" => 1, "end" => 4 } }) }
    it("rejects a unit_range on a stay") { rejects(doc_with { |d| price(d, "322")["unit_range"] = { "start" => 1 } }) }
    it("rejects a unit_range on a service rate") { rejects(doc_with { |d| price(d, "99213")["unit_range"] = { "start" => 1, "end" => 2 } }) }
    it("rejects a unit_range starting at 0") { rejects(doc_with { |d| price(d, "885")["unit_range"] = { "start" => 0 } }) }
    it("rejects a unit_range without start") { rejects(doc_with { |d| price(d, "885")["unit_range"] = { "end" => 2 } }) }
    it("rejects the old key names from and to") { rejects(doc_with { |d| price(d, "885")["unit_range"] = { "from" => 1, "to" => 2 } }) }
  end

  describe "episode" do
    it("rejects an episode without additional_information") { rejects(doc_with { |d| price(d, "TKR90").delete("additional_information") }) }
    it("rejects an episode without episode_start") { rejects(doc_with { |d| price(d, "TKR90").delete("episode_start") }) }
    it("rejects an episode without a window") { rejects(doc_with { |d| price(d, "TKR90").delete("unit_quantity") }) }
    it("rejects an episode window in minutes") { rejects(doc_with { |d| price(d, "TKR90")["unit_of_measure"] = "minute" }) }
    it("rejects an episode window of a fraction of a day") { rejects(doc_with { |d| price(d, "TKR90")["unit_quantity"] = 0.25 }) }
    it("rejects an unknown episode_start") { rejects(doc_with { |d| price(d, "TKR90")["episode_start"] = "referral" }) }
    it("rejects episode_start on a non-episode rate") { rejects(doc_with { |d| price(d, "99283")["episode_start"] = "first_visit" }) }
    it "rejects an episode on an ffs item" do
      rejects(doc_with { |d| i = item(d, "TKR90"); i["negotiation_arrangement"] = "ffs"; i.delete("bundled_codes") })
    end
  end

  describe "payment provision method" do
    it "accepts a percentage method without rate_unit" do
      accepts(doc_with { |d| m = provision_method(d); m.merge!("negotiated_type" => "percentage", "rate" => 80, "basis" => "billed_charges", "application" => "amount_above_threshold"); m.delete("rate_unit") })
    end
    it("accepts an encounter method") { accepts(doc_with { |d| m = provision_method(d); m["rate_unit"] = "encounter"; m.delete("application") }) }
    it "accepts a per-day method on a billed-charges trigger without application" do
      accepts(doc_with { |d| provision(d)["trigger"] = { "measure" => "billed_charges", "threshold" => 100000 }; provision_method(d).delete("application") })
    end
    it("rejects a dollar method without rate_unit") { rejects(doc_with { |d| provision_method(d).delete("rate_unit") }) }
    it("rejects a method rate_unit outside service, day, stay and encounter") { rejects(doc_with { |d| provision_method(d)["rate_unit"] = "time" }) }
    it("rejects a method rate_unit of episode") { rejects(doc_with { |d| provision_method(d)["rate_unit"] = "episode" }) }
    it("rejects a per-day method on a length-of-stay trigger without application") { rejects(doc_with { |d| provision_method(d).delete("application") }) }
    it "rejects a per-day method on a billed-charges trigger with application" do
      rejects(doc_with { |d| provision(d)["trigger"] = { "measure" => "billed_charges", "threshold" => 100000 } })
    end
    it("rejects a per-stay method with application") { rejects(doc_with { |d| provision_method(d)["rate_unit"] = "stay" }) }
    it "rejects a percentage method with rate_unit" do
      rejects(doc_with { |d| provision_method(d).merge!("negotiated_type" => "percentage", "rate" => 80, "basis" => "billed_charges", "application" => "amount_above_threshold") })
    end
    it("rejects a dollar method with basis") { rejects(doc_with { |d| provision_method(d)["basis"] = "billed_charges" }) }
    it("rejects per diem as a method negotiated_type") { rejects(doc_with { |d| provision_method(d)["negotiated_type"] = "per diem" }) }
  end

  describe "two prices for one code (README rule, checked outside the JSON schema)" do
    it("finds no gaps in the example") { expect(two_rate_gaps(base)).to eq([]) }
    it("flags two negotiated prices without text") { expect(two_rate_gaps(doc_with { |d| add_price(d, "99213", "negotiated_rate" => 95.0) })).to eq(["99213"]) }
    it "accepts two negotiated prices that each say when they apply" do
      doc = doc_with do |d|
        add_price(d, "99213", "negotiated_rate" => 95.0, "additional_information" => "Applies to new patients.")
        price(d, "99213")["additional_information"] = "Applies to established patients."
      end
      expect(two_rate_gaps(doc)).to eq([])
    end
    it "does not count blank text" do
      doc = doc_with do |d|
        add_price(d, "99213", "negotiated_rate" => 95.0, "additional_information" => "  ")
        price(d, "99213")["additional_information"] = "  "
      end
      expect(two_rate_gaps(doc)).to eq(["99213"])
    end
    it("needs no text for a fee schedule price beside the negotiated price") { expect(two_rate_gaps(doc_with { |d| add_price(d, "99213", "negotiated_type" => "fee schedule", "negotiated_rate" => 80.0) })).to eq([]) }
    it "flags matching prices in separate negotiated_rates entries for the same providers" do
      doc = doc_with { |d| nr = item(d, "99213")["negotiated_rates"]; nr << JSON.parse(JSON.generate(nr[0])) }
      expect(two_rate_gaps(doc)).to eq(["99213"])
    end
    it "does not let modifier order separate prices" do
      doc = doc_with { |d| price(d, "99213")["billing_code_modifiers"] = ["25", "59"]; add_price(d, "99213", "billing_code_modifiers" => ["59", "25"]) }
      expect(two_rate_gaps(doc)).to eq(["99213"])
    end
  end

  describe "tiers (README rule, checked outside the JSON schema)" do
    it("finds ordered, separate tiers in the example") { expect(tier_gaps(base)).to eq([]) }
    it("flags a tier that ends before it starts") { expect(tier_gaps(doc_with { |d| price(d, "885")["unit_range"] = { "start" => 5, "end" => 2 } })).to eq(["885"]) }
    it("flags overlapping tiers") { expect(tier_gaps(doc_with { |d| price(d, "885")["unit_range"] = { "start" => 1, "end" => 4 } })).to eq(["885"]) }
  end
end
