require "webrick"

# WEBrick's default file handler treats a matching If-Range as Not Modified.
# Browsers need the requested bytes (206), not a 304, when seeking in an MP4.
class DemoVideo < WEBrick::HTTPServlet::DefaultFileHandler
  def do_GET(req,res)
    if req["range"] && (validator=req["if-range"])
      stat=File.stat(@local_path)
      etag=format("%x-%x-%x",stat.ino,stat.size,stat.mtime.to_i)
      matches=validator==etag
      begin
        matches ||= Time.httpdate(validator).to_i>=stat.mtime.to_i
      rescue ArgumentError
        # A nonmatching or malformed entity tag requires the complete file.
      end
      req.header.delete("if-range")
      req.header.delete("range") unless matches
    end
    res["Accept-Ranges"]="bytes"
    res["Cache-Control"]="public, max-age=3600"
    super
  end
end
