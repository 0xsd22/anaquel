require "open3"

module CartaPDFReadback
  def pdf_pages(bytes)
    path=File.join(@tmp,"comprobante.pdf")
    File.binwrite(path,bytes)
    script=<<~'JS'
      ObjC.import('PDFKit');
      function run(args){
        const doc=$.PDFDocument.alloc.initWithURL($.NSURL.fileURLWithPath(args[0])),pages=[];
        for(let i=0;i<doc.pageCount;i++){
          const page=doc.pageAtIndex(i),box=page.boundsForBox(0);
          // PDFKit sometimes extracts text by column, even splitting a single
          // reference between columns. Read each printed row from left to right.
          const parts=page.selectionForRect(box).selectionsByLine,fragments=[];
          for(let j=0;j<parts.count;j++){
            const part=parts.objectAtIndex(j),origin=part.boundsForPage(page).origin;
            fragments.push({x:origin.x,y:origin.y,text:ObjC.unwrap(part.string)});
          }
          fragments.sort((a,b)=>b.y-a.y);
          const rows=[];
          for(const part of fragments){
            const last=rows[rows.length-1];
            if(last && Math.abs(last[0].y-part.y)<1)last.push(part);else rows.push([part]);
          }
          const text=rows.map(row=>row.sort((a,b)=>a.x-b.x).map(p=>p.text).join(" ")).join("\n");
          pages.push({width:box.size.width,height:box.size.height,text});
        }
        return JSON.stringify(pages);
      }
    JS
    out,err,status=Open3.capture3("/usr/bin/osascript","-l","JavaScript","-e",script,path)
    raise "Lectura PDF: "+err unless status.success?
    JSON.parse(out)
  end
end
