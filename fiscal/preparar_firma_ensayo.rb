require "fileutils"
require "tmpdir"
require_relative "firma_ensayo"
require_relative "ensayo_pac"

module Fiscal
  class SandboxSigner
    # Materialize the pinned public SAT test kit for an offline web process.
    def self.prepare(directory,kit,styles)
      stat=File.lstat(directory)
      raise Invalid,"Use una carpeta privada y vacía." unless stat.directory? && stat.uid==Process.uid && (stat.mode&0077).zero? && Dir.empty?(directory)
      verify_styles(styles)
      fixture=SatPublicFixture.new(kit)
      csd=fixture.cancellation_fields
      assets={"csd.cer"=>Base64.strict_decode64(csd.fetch("csdCer")),"csd.key"=>Base64.strict_decode64(csd.fetch("csdKey")),
              "clave.txt"=>csd.fetch("csdPassword")}
      Dir.mktmpdir("firma-sat-",File.dirname(File.expand_path(directory))) do |temp|
        bundle=File.join(temp,"firma")
        Dir.mkdir(bundle,0700)
        assets.each{|name,data| File.open(File.join(bundle,name),"wbx",0600){|file|file.write(data)}}
        destination=File.join(bundle,"xslt")
        Dir.mkdir(destination,0700)
        Dir.glob(File.join(styles,"*.xslt")).each{|file|FileUtils.copy_file(file,File.join(destination,File.basename(file)))}
        verify_styles(destination)
        File.rename(bundle,directory)
      end
    end
  end
end

if __FILE__==$PROGRAM_NAME
  abort "Uso: preparar_firma_ensayo.rb CARPETA_PRIVADA_VACÍA ZIP_PÚBLICO_SAT XSLT_DEL_ENSAYO" unless ARGV.size==3
  File.umask(0077)
  Fiscal::SandboxSigner.prepare(*ARGV)
  puts "Firma de ensayo preparada. Revise las claves del producto en Facturación antes de generar el CFDI."
end
