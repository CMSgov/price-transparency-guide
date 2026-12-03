require "spec_helper"
require "json"
require "pathname"
require "json_schemer"

# Tests for rate_unit and its companion fields on the negotiated price object,
# the rate_unit on payment provision methods, and the README rule for codes
# that carry more than one price for the same providers and setting.
describe "in network schema: rate units" do
  let(:schema_path) { Pathname.new("../schemas/in-network-rates/in-network-rates.json") }
  let(:schemer) { JSONSchemer.schema(schema_path) }
  let(:example_path) { "../examples/in-network-rates/in-network-rates-rate-units-sample.json" }
  let(:base) { JSON.parse(File.read(example_path)) }
  let(:items) { base["in_network"].each_with_index.to_h { |item, i| [item["billing_code"], i] } }

  # A fresh copy of the example, changed by the block.
  def doc_with
    doc = JSON.parse(JSON.generate(base))
    yield doc
    doc
  end

  def price(doc, code, idx = 0)
    doc["in_network"][items[code]]["negotiated_rates"][0]["negotiated_prices"][idx]
  end

  def item(doc, code)
    doc["in_network"][items[code]]
  end

  def provision_method(doc)
    doc["payment_provisions"][0]["method"]
  end

  # Codes with two or more prices for the same providers, billing class,
  # setting and modifiers, not told apart by unit_range, where any of those
  # prices lacks additional_information.
  def two_rate_gaps(doc)
    doc["in_network"].flat_map do |it|
      it["negotiated_rates"].flat_map do |nr|
        nr["negotiated_prices"]
          .group_by { |p| [p["billing_class"], p["setting"], p["billing_code_modifiers"] || [], p["unit_range"]] }
          .values
          .select { |ps| ps.size > 1 && !ps.all? { |p| p["additional_information"] } }
          .map { it["billing_code"] }
      end
    end
  end

  def accepts(doc)
    expect(schemer.validate(doc).map { |e| "#{e['data_pointer']}: #{e['type']}" }).to eq([])
  end

  def rejects(doc)
    expect(schemer.valid?(doc)).to be_falsey
  end

  describe "examples" do
    it "validates the rate units example" do
      accepts(base)
    end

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
    it "accepts a percentage with rate_unit stay on an inpatient rate" do
      accepts(doc_with { |d| p = price(d, "885"); p.delete("unit_range"); p.merge!("rate_unit" => "stay", "negotiated_type" => "percentage", "negotiated_rate" => 60) })
    end
    it("rejects a percentage with billing_unit") { rejects(doc_with { |d| price(d, "97116")["rate_unit"] = "billing_unit" }) }
    it("rejects a percentage with conversion_factor") { rejects(doc_with { |d| price(d, "97116").merge!("rate_unit" => "conversion_factor", "relative_value_scale" => "rbrvs") }) }
    it("rejects a percentage with quantity") { rejects(doc_with { |d| price(d, "97116").merge!("rate_unit" => "quantity", "unit_quantity" => 1, "unit_of_measure" => "each") }) }
    it("rejects a percentage episode") { rejects(doc_with { |d| price(d, "TKR90").merge!("negotiated_type" => "percentage", "negotiated_rate" => 40) }) }
  end

  describe "quantity and time" do
    it("accepts time over a 30-day period") { accepts(doc_with { |d| price(d, "G0156").merge!("unit_quantity" => 30, "unit_of_measure" => "day") }) }
    it("accepts time per week") { accepts(doc_with { |d| price(d, "G0156").merge!("unit_quantity" => 1, "unit_of_measure" => "week") }) }
    it("accepts quantity per square centimeter") { accepts(doc_with { |d| price(d, "J9271").merge!("unit_quantity" => 1, "unit_of_measure" => "cm2") }) }
    it("accepts quantity per millicurie") { accepts(doc_with { |d| price(d, "J9271").merge!("unit_quantity" => 1, "unit_of_measure" => "mci") }) }
    it("rejects quantity without unit_quantity") { rejects(doc_with { |d| price(d, "J9271").delete("unit_quantity") }) }
    it("rejects quantity without unit_of_measure") { rejects(doc_with { |d| price(d, "J9271").delete("unit_of_measure") }) }
    it("rejects quantity in a time measure") { rejects(doc_with { |d| price(d, "J9271")["unit_of_measure"] = "minute" }) }
    it("rejects time in an amount measure") { rejects(doc_with { |d| price(d, "G0156")["unit_of_measure"] = "mg" }) }
    it("rejects time without unit_quantity") { rejects(doc_with { |d| price(d, "G0156").delete("unit_quantity") }) }
    it("rejects time of exactly one day (use rate_unit day)") { rejects(doc_with { |d| price(d, "G0156").merge!("unit_quantity" => 1, "unit_of_measure" => "day") }) }
    it("rejects a unit_quantity of zero") { rejects(doc_with { |d| price(d, "J9271")["unit_quantity"] = 0 }) }
    it("rejects an unknown unit_of_measure (cc)") { rejects(doc_with { |d| price(d, "J9271")["unit_of_measure"] = "cc" }) }
    it("rejects an unknown unit_of_measure (sq_in)") { rejects(doc_with { |d| price(d, "J9271")["unit_of_measure"] = "sq_in" }) }
    it("rejects unit_quantity alone on a billing_unit rate") { rejects(doc_with { |d| price(d, "97110")["unit_quantity"] = 15 }) }
    it("rejects unit_of_measure alone on a billing_unit rate") { rejects(doc_with { |d| price(d, "97110")["unit_of_measure"] = "minute" }) }
  end

  describe "conversion_factor" do
    it("accepts the rbrvs scale without a time unit") { accepts(doc_with { |d| price(d, "99213").merge!("rate_unit" => "conversion_factor", "relative_value_scale" => "rbrvs") }) }
    it("accepts cms_anesthesia with an hour time unit") { accepts(doc_with { |d| price(d, "00813").merge!("unit_quantity" => 1, "unit_of_measure" => "hour") }) }
    it("accepts an apr_drg conversion factor") { accepts(doc_with { |d| price(d, "470")["relative_value_scale"] = "apr_drg" }) }
    it("rejects a conversion_factor without relative_value_scale") { rejects(doc_with { |d| price(d, "00812").delete("relative_value_scale") }) }
    it("rejects an asa conversion factor without a time unit") { rejects(doc_with { |d| p = price(d, "00812"); p.delete("unit_quantity"); p.delete("unit_of_measure") }) }
    it("rejects an asa time unit in an amount measure") { rejects(doc_with { |d| price(d, "00812")["unit_of_measure"] = "ml" }) }
    it("rejects an asa conversion factor in months") { rejects(doc_with { |d| price(d, "00812").merge!("unit_quantity" => 1, "unit_of_measure" => "month") }) }
    it("rejects cms_anesthesia without a time unit") { rejects(doc_with { |d| p = price(d, "00813"); p.delete("unit_quantity"); p.delete("unit_of_measure") }) }
    it("rejects an rbrvs conversion factor with a time unit") { rejects(doc_with { |d| price(d, "00812")["relative_value_scale"] = "rbrvs" }) }
    it("rejects an ms_drg conversion factor with a time unit") { rejects(doc_with { |d| price(d, "470").merge!("unit_quantity" => 15, "unit_of_measure" => "minute") }) }
    it("rejects an unknown relative_value_scale (apg)") { rejects(doc_with { |d| price(d, "470")["relative_value_scale"] = "apg" }) }
    it("rejects relative_value_scale on a service rate") { rejects(doc_with { |d| price(d, "99213")["relative_value_scale"] = "rbrvs" }) }
  end

  describe "setting, encounter and stay" do
    it("rejects a stay on an outpatient rate") { rejects(doc_with { |d| price(d, "322")["setting"] = "outpatient" }) }
    it("rejects an encounter on an inpatient rate") { rejects(doc_with { |d| price(d, "99283")["setting"] = "inpatient" }) }
    it "rejects excluded_codes on a service rate" do
      rejects(doc_with { |d| price(d, "99213")["excluded_codes"] = [{ "billing_code_type" => "HCPCS", "billing_code_type_version" => "2027", "billing_code" => "C1776" }] })
    end
    it("rejects empty excluded_codes") { rejects(doc_with { |d| price(d, "27130")["excluded_codes"] = [] }) }
  end

  describe "unit_range" do
    it("accepts a unit_range on a billing_unit rate") { accepts(doc_with { |d| price(d, "97110")["unit_range"] = { "from" => 1, "to" => 4 } }) }
    it("rejects a unit_range on a stay") { rejects(doc_with { |d| price(d, "322")["unit_range"] = { "from" => 1 } }) }
    it("rejects a unit_range on a service rate") { rejects(doc_with { |d| price(d, "99213")["unit_range"] = { "from" => 1, "to" => 2 } }) }
    it("rejects a unit_range starting at 0") { rejects(doc_with { |d| price(d, "885")["unit_range"] = { "from" => 0 } }) }
    it("rejects a unit_range without from") { rejects(doc_with { |d| price(d, "885")["unit_range"] = { "to" => 2 } }) }
  end

  describe "episode" do
    it("rejects an episode without additional_information") { rejects(doc_with { |d| price(d, "TKR90").delete("additional_information") }) }
    it("rejects an episode without episode_start") { rejects(doc_with { |d| price(d, "TKR90").delete("episode_start") }) }
    it("rejects an episode without a window") { rejects(doc_with { |d| price(d, "TKR90").delete("unit_quantity") }) }
    it("rejects an episode window in minutes") { rejects(doc_with { |d| price(d, "TKR90")["unit_of_measure"] = "minute" }) }
    it("rejects an unknown episode_start") { rejects(doc_with { |d| price(d, "TKR90")["episode_start"] = "referral" }) }
    it("rejects episode_start on a non-episode rate") { rejects(doc_with { |d| price(d, "99283")["episode_start"] = "first_visit" }) }
    it "rejects an episode on an ffs item" do
      rejects(doc_with { |d| i = item(d, "TKR90"); i["negotiation_arrangement"] = "ffs"; i.delete("bundled_codes") })
    end
  end

  describe "NDC items" do
    it "accepts an NDC item priced per quantity" do
      accepts(doc_with { |d| item(d, "J9271").merge!("billing_code_type" => "NDC", "billing_code" => "00006302602") })
    end
    it "rejects an NDC item priced per billing_unit" do
      rejects(doc_with { |d| item(d, "J9317").merge!("billing_code_type" => "NDC", "billing_code" => "55513022201") })
    end
  end

  describe "payment provision method" do
    it "accepts a percentage method without rate_unit" do
      accepts(doc_with { |d| m = provision_method(d); m.merge!("negotiated_type" => "percentage", "rate" => 80, "basis" => "billed_charges", "application" => "amount_above_threshold"); m.delete("rate_unit") })
    end
    it("accepts an encounter method") { accepts(doc_with { |d| m = provision_method(d); m["rate_unit"] = "encounter"; m.delete("application") }) }
    it("rejects a dollar method without rate_unit") { rejects(doc_with { |d| provision_method(d).delete("rate_unit") }) }
    it("rejects a method rate_unit outside service, day, stay and encounter") { rejects(doc_with { |d| provision_method(d)["rate_unit"] = "time" }) }
    it("rejects a method rate_unit of episode") { rejects(doc_with { |d| provision_method(d)["rate_unit"] = "episode" }) }
    it("rejects a per-day method without application") { rejects(doc_with { |d| provision_method(d).delete("application") }) }
    it("rejects a per-stay method with application") { rejects(doc_with { |d| provision_method(d)["rate_unit"] = "stay" }) }
    it "rejects a percentage method with rate_unit" do
      rejects(doc_with { |d| provision_method(d).merge!("negotiated_type" => "percentage", "rate" => 80, "basis" => "billed_charges", "application" => "amount_above_threshold") })
    end
    it("rejects a dollar method with basis") { rejects(doc_with { |d| provision_method(d)["basis"] = "billed_charges" }) }
    it("rejects per diem as a method negotiated_type") { rejects(doc_with { |d| provision_method(d)["negotiated_type"] = "per diem" }) }
  end

  describe "two prices for one code (README rule, checked outside the JSON schema)" do
    it("finds no gaps in the example") { expect(two_rate_gaps(base)).to eq([]) }
    it("flags two rates on 52356 without additional_information") { expect(two_rate_gaps(doc_with { |d| price(d, "52356", 1).delete("additional_information") })).to eq(["52356"]) }
    it("needs no text for tiers told apart by unit_range") { expect(two_rate_gaps(doc_with { |d| price(d, "885") })).to eq([]) }
    it("flags two tiers with the same unit_range") { expect(two_rate_gaps(doc_with { |d| price(d, "885", 1)["unit_range"] = { "from" => 1, "to" => 2 } })).to eq(["885"]) }
  end
end
