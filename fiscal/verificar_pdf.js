// Read a Chromium PDF through macOS PDFKit, independently of the source HTML.
ObjC.import('PDFKit')
ObjC.import('AppKit')
function run(args) {
  const doc = $.PDFDocument.alloc.initWithURL($.NSURL.fileURLWithPath(args[0]))
  if (!doc || Number(doc.pageCount) !== 1) throw Error('La factura debe ocupar una página')
  const page = doc.pageAtIndex(0)
  const bounds = page.boundsForBox(0)
  const width = Number(bounds.size.width), height = Number(bounds.size.height)
  if (Math.abs(width - 612) > 1 || Math.abs(height - 792) > 1) throw Error('Se requiere papel carta')
  const image = page.thumbnailOfSizeForBox($.NSMakeSize(width * 3, height * 3), 0)
  const bitmap = $.NSBitmapImageRep.imageRepWithData(image.TIFFRepresentation)
  const png = bitmap.representationUsingTypeProperties($.NSBitmapImageFileTypePNG, $({}))
  if (!png.writeToFileAtomically(args[1], true)) throw Error('No se rasterizó el PDF')
  return JSON.stringify({text:ObjC.unwrap(doc.string), width:width, height:height, pages:Number(doc.pageCount)})
}
