require 'minitest/autorun'
require 'tmpdir'
require_relative '../app'
require_relative '../bin/reposicion'

class ReorderAgentTest < Minitest::Test
  Request=Struct.new(:request_method,:path,:query,:headers,:body) { def [](key); headers[key]; end }
  Response=Struct.new(:status,:body,:headers) { def []=(key,value); headers[key]=value; end }

  # Only the socket is replaced. Routes, permissions, JSON, idempotency and SQLite are real.
  class Transport
    attr_accessor :use_ssl,:open_timeout,:read_timeout,:before_post,:after_post
    attr_reader :posts
    def initialize(app)
      @app=app;@posts=[]
    end
    def start; yield self; end
    def request(req)
      uri=URI.parse(req.path)
      incoming=Request.new(req.method,uri.path,URI.decode_www_form(uri.query.to_s).to_h,req.each_header.to_h,req.body)
      if req.method=='POST'
        @posts << [req['idempotency-key'], JSON.parse(req.body)]
        before_post&.call
      end
      response=Response.new(200,nil,{})
      @app.call(incoming,response)
      after_post&.call(response) if req.method=='POST'
      code=response.status.to_s
      http=Net::HTTPResponse::CODE_TO_OBJ.fetch(code).new('1.1',code,'')
      http.instance_variable_set(:@read,true);http.body=response.body
      http
    end
  end

  def setup
    @dir=Dir.mktmpdir('anaquel-reposicion-');path=File.join(@dir,'tienda.sqlite')
    @db=Database.new(path);@db.setup
    roles={'agente'=>['compras_agente','Sala'],'caja'=>['caja','Sala'],'otra'=>['compras_agente','Otra']}
    actors=roles.to_h{|token,(role,location)|[Digest::SHA256.hexdigest(token),{'operator'=>'Misma persona','role'=>role,'location'=>location}]}
    @transport=Transport.new(App.new(path,actors))
    @state_dir=File.join(@dir,'revisiones')
    @key='revision-sintetica'
    @filters={'area'=>'libreria','distribuidor'=>'Edición & Hijos'}
  end
  def teardown; @db.close;FileUtils.remove_entry(@dir); end
  def item(id,area:'libreria',supplier:'Edición & Hijos',location:'Sala')
    @db.rows("INSERT INTO books VALUES (?,NULL,?,?,'',100,NULL)",id,id,'Producto '+id)
    @db.rows('INSERT INTO book_business_source VALUES (?,?,NULL,?)',id,area,'Ensayo')
    @db.rows('INSERT INTO book_distributors VALUES (?,?,?)',id,'1',supplier)
    @db.rows('INSERT INTO stock VALUES (?,?,0)',id,location)
    @db.rows('INSERT INTO demand_history VALUES (?,?,?,15)',id,location,Date.today.iso8601)
  end
  def agent(token='agente'); ReorderAgent.new('http://127.0.0.1/api/v1',token,state_dir:@state_dir); end
  def with_app(&block); Net::HTTP.stub(:new,->(*){@transport},&block); end
  def drafts; @db.rows('SELECT * FROM purchase_drafts'); end

  def test_area_supplier_branch_and_scoped_agent_through_http
    item('a');item('b',supplier:'Otra editorial');item('c',area:'restaurante');item('d',location:'Otra')
    opts=ReorderAgent.options(['--area',' LIBRERÍA ','--distribuidor','Edición & Hijos'])
    assert_equal @filters,opts[:filters]
    assert_raises(OptionParser::InvalidArgument){ReorderAgent.options(['--area','Alimentos'])}
    assert_raises(OptionParser::InvalidArgument){ReorderAgent.options(['--aceptar-cambios'])}
    with_app do
      output,_=capture_io { assert_equal ['a'],agent.review(filters:opts[:filters]).map{|r|r['id']} }
      assert_includes output,'Pedir 7';refute File.exist?(@state_dir)
      capture_io { agent.review(@key,filters:opts[:filters]) }
      key,body=@transport.posts.first
      assert_equal({'origen'=>'reposicion','lines'=>[{'book'=>'a','quantity'=>7,'sugerida'=>7}]},body)
      assert_equal 7,JSON.parse(drafts.fetch(0).fetch('lines')).first.dig('reposicion','sugerida')
      assert_empty @db.rows('SELECT id FROM purchase_orders')
      %w[caja otra].each do |token|
        e=assert_raises(RuntimeError){agent(token).call('compras/borradores',body,key)}
        assert_includes e.message,'403'
      end
      assert_raises(RuntimeError){agent.review(@key,filters:{'area'=>'restaurante'})}
      assert_equal 1,drafts.size
      assert_equal 0600,File.stat(Dir.glob(File.join(@state_dir,'*.json')).first).mode & 0777
    end
  end

  def test_empty_review_stays_empty_on_retry
    with_app do
      capture_io { assert_empty agent.review(@key,filters:@filters) }
      item('nuevo')
      capture_io { assert_empty agent.review(@key,filters:@filters) }
      assert_empty @transport.posts
      capture_io { assert_equal ['nuevo'],agent.review(filters:@filters).map{|r|r.fetch('id')} }
    end
  end

  def test_a_second_change_requires_a_second_review
    item('libro')
    @transport.before_post=lambda do
      attempts=@transport.posts.size
      @db.rows("UPDATE stock SET quantity=? WHERE book='libro'",attempts) if attempts<=2
    end
    with_app do
      first,_=capture_io { assert_raises(RuntimeError){agent.review(@key)} }
      assert_includes first,'Antes 7. Ahora 6'
      second,_=capture_io { assert_raises(RuntimeError){agent.review(@key,accept_changes:true)} }
      assert_includes second,'Antes 6. Ahora 5'
      assert_empty drafts
      capture_io { assert_raises(RuntimeError){agent.review(@key)} }
      assert_equal 2,@transport.posts.size
      capture_io { agent.review(@key,accept_changes:true) }
      assert_equal 5,JSON.parse(drafts.fetch(0).fetch('lines')).first.fetch('quantity')
    end
  end

  def test_partial_batches_stale_work_and_lost_reply_resume
    @db.transaction { 202.times { |i|item(format('LIB-%03d',i)) } }
    @transport.before_post=lambda do
      if @transport.posts.size==2
        @db.rows("UPDATE stock SET quantity=1 WHERE book='LIB-200'")
        @db.rows("UPDATE stock SET quantity=10 WHERE book='LIB-201'")
      end
    end
    with_app do
      out,_=capture_io { assert_raises(RuntimeError){agent.review(@key,filters:@filters)} }
      assert_includes out,'Antes 7. Ahora 6';assert_includes out,'Ya no requiere reposición'
      assert_equal [200,2],@transport.posts.map{|_,b|b['lines'].size};assert_equal 1,drafts.size
      capture_io { assert_raises(RuntimeError){agent.review(@key,filters:@filters)} }
      assert_equal 2,@transport.posts.size
      item('NUEVO')
      @transport.after_post=lambda do |res|
        if res.status==200
          @transport.after_post=nil
          raise IOError,'Conexión interrumpida después de guardar'
        end
      end
      capture_io { assert_raises(IOError){agent.review(@key,filters:@filters,accept_changes:true)} }
      assert_equal 2,drafts.size
      capture_io { agent.review(@key,filters:@filters);agent.review(@key,filters:@filters) }
      assert_equal 4,@transport.posts.size
      assert_equal @transport.posts[2],@transport.posts[3]
      assert_equal @transport.posts[1][0],@transport.posts[2][0]
      assert_equal [{'book'=>'LIB-200','sugerida'=>6,'quantity'=>6}],@transport.posts.last.last['lines']
      assert_equal [1,200],drafts.map{|d|JSON.parse(d.fetch('lines')).size}.sort
      assert_empty @db.rows('SELECT id FROM purchase_orders')
    end
  end
end
