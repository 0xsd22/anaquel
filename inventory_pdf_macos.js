ObjC.import("PDFKit");
ObjC.import("AppKit");
ObjC.import("Vision");

function run(args){
  const doc=$.PDFDocument.alloc.initWithURL($.NSURL.fileURLWithPath(args[0]));
  function fail(reason){return JSON.stringify({error:reason});}
  if(!doc || doc.isLocked || !Number(doc.pageCount))return fail("El PDF no se puede abrir. Revise si está dañado o protegido.");
  if(doc.pageCount>25)return fail("El PDF supera 25 páginas.");
  const pages=[];let scans=0,total=0;
  for(let i=0;i<doc.pageCount;i++){
    const page=doc.pageAtIndex(i),box=page.boundsForBox(0),text=ObjC.unwrap(page.string)||"";
    if(text.length>35000 || (total+=text.length)>150000)return fail("El PDF tiene demasiado texto.");
    const words=[],token=/\S+/g;let match;
    while((match=token.exec(text))){
      const selected=page.selectionForRange($.NSMakeRange(match.index,match[0].length));
      const bounds=selected.boundsForPage(page),w=bounds.size.width,h=bounds.size.height;
      if(w>0 && h>0)words.push([bounds.origin.x,box.size.height-bounds.origin.y-h,w,h,match[0],false]);
    }
    if(words.length>=4 && /\d/.test(text)){pages.push({mode:"text",words:words});continue;}
    if(scans++>=4){pages.push({mode:"unread",words:words,reason:"Página sin texto suficiente. Divida el PDF para reconocer un máximo de cuatro páginas escaneadas por archivo."});continue;}
    try{
      const ratio=1800/Math.max(box.size.width,box.size.height),w=Math.round(box.size.width*ratio),h=Math.round(box.size.height*ratio);
      const raster=page.thumbnailOfSizeForBox($.NSMakeSize(w,h),0);
      const request=$.VNRecognizeTextRequest.alloc.init;
      request.recognitionLevel=0;request.recognitionLanguages=["es-ES","en-US"];request.usesLanguageCorrection=false;
      const handler=$.VNImageRequestHandler.alloc.initWithDataOptions(raster.TIFFRepresentation,$({})),err=Ref();
      const found=[];
      if(handler.performRequestsError($.NSArray.arrayWithObject(request),err)){
        const obs=request.results;
        for(let j=0;j<obs.count;j++){
          const best=obs.objectAtIndex(j).topCandidates(1).firstObject;
          const line=ObjC.unwrap(best.string),re=/\S+/g;let m;
          while((m=re.exec(line))){
            const shape=best.boundingBoxForRangeError($.NSMakeRange(m.index,m[0].length),Ref());
            const b=shape.boundingBox;
            if(b.size.width && b.size.height)found.push([b.origin.x*w,(1-b.origin.y-b.size.height)*h,b.size.width*w,b.size.height*h,m[0],Number(best.confidence)<0.8]);
          }
        }
      }
      pages.push({mode:found.length?"ocr":"unread",words:found.length?found:words});
    }catch(error){pages.push({mode:"unread",words:words});}
  }
  return JSON.stringify(pages);
}
