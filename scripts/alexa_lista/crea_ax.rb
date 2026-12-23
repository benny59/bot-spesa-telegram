# Crea (se manca) l'ospite AX nel gruppo SPESA (id 17) e un suo token personale in ~/spesa/.alexa_token_ax.
# Da lanciare sull'A51:  ruby ~/spesa/scripts/alexa_lista/crea_ax.rb
Dir.chdir(File.expand_path("~/spesa"))
require "./db"
require "./models/ospiti"
require "./models/api_token"

file = File.expand_path("~/spesa/.alexa_token_ax")
abort "esiste già #{file}: mi fermo" if File.exist?(file)

r = Ospiti.aggiungi("AX", 17, 238095683)
token = ApiToken.emetti(r[:user_id], "alexa-poller (AX)")
File.write(file, token)
File.chmod(0o600, file)
puts "AX: user_id=#{r[:user_id]} nuovo=#{r[:nuovo]} - token salvato in #{file} (#{token.length} caratteri)"
