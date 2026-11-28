module Fiscal
  module IncomePayments
    class Invalid < StandardError; end

    # A nil entry represents a leading card payment whose subtype was never recorded.
    def self.predominant(db,sale,total,request_id:nil)
      rows=db.rows(<<~SQL,sale)
        SELECT p.method,p.amount,c.tarjeta_tipo FROM payments p
        LEFT JOIN sale_card_types c ON c.sale=p.sale AND c.method=p.method WHERE p.sale=?
      SQL
      unless total.is_a?(Integer) && total.positive? &&
          rows.all?{|p|%w[efectivo tarjeta].include?(p["method"]) && p["amount"].is_a?(Integer) && p["amount"]>=0} &&
          rows.sum{|p|p["amount"]}==total
        raise Invalid,"Los pagos registrados deben cubrir exactamente el total de la venta."
      end
      highest=rows.map{|p|p.fetch("amount")}.max
      leaders=rows.select{|p|p["amount"]==highest}
      if request_id && leaders.any?{|p|p["method"]=="tarjeta" && p["tarjeta_tipo"].nil?}
        evidence=db.one(<<~SQL,request_id,sale)
          SELECT e.tarjeta_tipo FROM invoice_request_card_evidence e JOIN invoice_requests r ON r.id=e.request_id
          JOIN sales s ON s.id=r.sale JOIN shifts t ON t.id=s.shift AND t.location=r.location WHERE r.id=? AND r.sale=?
        SQL
      end
      leaders.map do |p|
        p["method"]=="efectivo" ? "01" : {"debito"=>"28","credito"=>"04"}[p["tarjeta_tipo"] || evidence&.fetch("tarjeta_tipo")]
      end
    end
  end
end
