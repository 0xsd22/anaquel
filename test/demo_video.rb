require "minitest/autorun"
require "tmpdir"
require "stringio"
require_relative "../demo/video"

class DemoVideoTest < Minitest::Test
  def test_range_validators_support_browser_seeking
    Dir.mktmpdir("anaquel-video-test") do |dir|
      path=File.join(dir,"sample.mp4");File.binwrite(path,"0123456789")
      handler=DemoVideo.new(WEBrick::Config::HTTP,path)
      serve=->(headers){
        req=WEBrick::HTTPRequest.new(WEBrick::Config::HTTP)
        req.parse(StringIO.new("GET /anaquel-demo.mp4 HTTP/1.1\r\nHost: localhost\r\n"+headers+"\r\n"))
        res=WEBrick::HTTPResponse.new(WEBrick::Config::HTTP)
        begin
          handler.do_GET(req,res)
        rescue WEBrick::HTTPStatus::Status=>e
          res.status=e.code
        end
        res.body.close if res.body.respond_to?(:close)
        res
      }
      full=serve.call("")
      assert_equal "bytes",full["accept-ranges"]
      assert_equal "video/mp4",full["content-type"]
      [full["etag"],File.mtime(path).httpdate].each do |validator|
        part=serve.call("Range: bytes=5-9\r\nIf-Range: #{validator}\r\n")
        assert_equal 206,part.status
        assert_equal "bytes 5-9/10",part["content-range"]
        assert_equal "5",part["content-length"]
      end
      changed=serve.call("Range: bytes=5-9\r\nIf-Range: old-version\r\n")
      assert_equal 200,changed.status
      assert_nil changed["content-range"]
      assert_equal "10",changed["content-length"]
      assert_equal 416,serve.call("Range: bytes=50-99\r\n").status
    end
  end
end
