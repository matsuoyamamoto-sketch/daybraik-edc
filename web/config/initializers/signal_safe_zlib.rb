# frozen_string_literal: true

# rubyzip の圧縮を、シグナルで落ちないようにする（lib/edc/signal_safe_zlib.rb）
Zip::Deflater.prepend(Edc::SignalSafeZlib::ZipDeflater)
