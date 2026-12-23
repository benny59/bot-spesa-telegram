# Emette un token personale a nome di Marco (238095683) in ~/spesa/.alexa_token_marco, per importare la lista Alexa
# "personale" nella sua lista personale. Da lanciare sull'A51:  ruby ~/spesa/scripts/alexa_lista/crea_token_marco.rb
Dir.chdir(File.expand_path("~/spesa"))
require "./db"
require "./models/api_token"

file = File.expand_path("~/spesa/.alexa_token_marco")
abort "esiste già #{file}: mi fermo" if File.exist?(file)

token = ApiToken.emetti(238095683, "alexa-poller (lista personale)")
File.write(file, token)
File.chmod(0o600, file)
puts "token salvato in #{file} (#{token.length} caratteri)"
