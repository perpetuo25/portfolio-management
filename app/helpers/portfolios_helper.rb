module PortfoliosHelper
  ASSET_COLORS = [ "#315bef", "#1aa8a1", "#9b72df", "#eead49", "#e07887", "#6d8aab" ].freeze

  def asset_color(index)
    ASSET_COLORS[index % ASSET_COLORS.size]
  end

  def usd(value)
    number_to_currency(value, unit: "$", precision: 2)
  end

  def decimal_input(value)
    value.is_a?(BigDecimal) ? value.to_s("F") : value
  end

  def compact_decimal(value)
    number_with_precision(value, precision: 12, strip_insignificant_zeros: true, delimiter: ",")
  end

  def weight_label(value)
    value.nil? ? "—" : number_to_percentage(value * 100, precision: 2, strip_insignificant_zeros: true)
  end

  def holding_input(row, field)
    submitted = @holding_inputs&.find { |input| input["stock_id"].to_s == row.fetch(:stock_id).to_s }
    return submitted[field.to_s] if submitted

    value = field == :target_percentage ? row.fetch(:target_weight) * 100 : row.fetch(field)
    decimal_input(value)
  end

  # SVG geometry only; financial weights are supplied by Portfolio.
  def donut_segments(rows, weight_key)
    offset = BigDecimal("0")
    rows.each_with_index.map do |row, index|
      length = (row[weight_key] || BigDecimal("0")) * 100
      segment = { length: length.to_s("F"), gap: (100 - length).to_s("F"),
                  offset: (-offset).to_s("F"), color: asset_color(index) }
      offset += length
      segment
    end
  end
end
