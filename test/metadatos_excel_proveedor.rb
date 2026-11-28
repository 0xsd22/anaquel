require "minitest/autorun"
require_relative "inventory_file_reader"

class SupplierSpreadsheetFieldsTest < Minitest::Test
  PRICE=%w[precio_unitario tipo_precio moneda].freeze
  NAMES=%w[autor editorial distribuidor materia].freeze
  STYLES=<<~XML.freeze
    <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
      <numFmts><numFmt numFmtId="164" formatCode="&quot;MXN&quot;#,##0.00"/></numFmts>
      <cellXfs><xf numFmtId="0"/><xf numFmtId="164"/><xf numFmtId="7"/><xf numFmtId="10"/></cellXfs>
    </styleSheet>
  XML

  def extract(*rows)
    raw=SupplierFileFixture.xlsx(rows,styles:STYLES)
    SupplierFile.extract("plantilla.xlsx",raw)
  end

  def test_named_columns_and_precise_pvp_are_independent_of_cost_and_line_amount
    headings=["Código","Cantidad","Autor","Editorial","Distribuidora","Materia","Costo unitario","Subtotal","Precio de venta al público (MXN)"]
    a,b=extract(headings,["001",3,"María Ruiz","Azul","Río","Poesía",101,303,{number:"29.75"}],
      ["002",1,"F. Gómez","Otra","B","Arte",99,99,"$1,205.03"])
    assert_equal ["001",3,"María Ruiz","Azul","Río","Poesía",2975,"pvp","MXN"],a.values_at("codigo","quantity",*NAMES,*PRICE)
    assert_equal [120503,"pvp","MXN"],b.values_at(*PRICE)
    plain=extract(["ISBN","Cantidad","Costo","Subtotal","Categoría contable"],["0002",4,155,620,"IV"]).first
    assert_equal({},plain.slice(*PRICE,*NAMES))
    missing=extract(["ISBN","PVP (MXN)"],["0002",300]).first
    assert_nil missing["quantity"]
    assert_equal [30000,"pvp","MXN"],missing.values_at(*PRICE)
  end

  def test_currency_must_be_documented_and_consistent
    h=["Código","Cant.","P.V.P.","Moneda"]
    rows=extract(h,["A",1,"22,05",nil],["B",1,"$44",nil],["C",1,"33.75","pesos mexicanos"],
      ["D",2,"MXN 1.234,05",nil],["E",3,"45 MXN","USD"],["F",2,"1,234","MXN"],["G",3,4,{formula:"1+1"}])
    assert_equal [[2205,"pvp",nil],[4400,"pvp",nil],[3375,"pvp","MXN"],[123405,"pvp","MXN"]],rows.first(4).map{|r|r.values_at(*PRICE)}
    rows.drop(4).each{|r|assert_empty r.slice(*PRICE); refute_empty r["advertencias"]}
    prices=extract(["Código","Cantidad","PVP (MXN)","Precio de venta al público (USD)"],["A",1,8,2]).first
    assert_empty prices.slice(*PRICE)
    wrong=extract(["Código","Cantidad","PVP (MXN)"],["A",1,"9 USD"]).first
    assert_empty wrong.slice(*PRICE)
  end

  def test_duplicate_formula_and_unsafe_excel_styles
    head=["Código","Cantidad","Autor","Autor","Editorial","Distribuidor","Materia","PVP"]
    a,b,c,d=extract(head,["A",2,"A","B",{formula:"2+2"},"Proveedor","=Referencia",{number:"30.50",style:1}],
      ["B",3,nil,nil,"Azul","Río","Texto",{number:"50.12",style:2}],
      ["C",4,"X",nil,nil,"Otro","Literatura",{number:"0.5",style:3}],
      ["D",5,"Y","Z",nil,"Otro","Literatura",{formula:"7*3",number:"21",style:1}])
    assert_equal [nil,nil,"Proveedor",nil,3050,"pvp","MXN"],a.values_at(*NAMES,*PRICE)
    assert_equal [5012,"pvp",nil],b.values_at(*PRICE)
    assert_empty c.slice(*PRICE)
    assert_empty d.slice(*PRICE)
    assert_nil d["autor"]
    h=["Código","Cantidad","PVP (MXN)"]
    styled_count=extract(h,["A",{number:4,style:1},{number:3,style:1}]).first
    assert_nil styled_count["quantity"]
    assert_equal 300,styled_count["precio_unitario"]
  end
end
