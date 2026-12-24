/* Configuration publique de GLORE. À remplir après création du projet Supabase (Settings > API) :
   - supabaseUrl : l'URL du projet (https://xxxx.supabase.co)
   - anonKey     : la clé « anon » / « publishable » (publique par conception ; protégée par les règles RLS)
   JAMAIS la clé « service_role » ici : elle va uniquement dans les variables secrètes de Cloudflare Pages. */

window.GLORE_CONFIG = { supabaseUrl: "https://quugvisfbfxtajcjhppv.supabase.co", anonKey: "COLLE_TA_CLE_PUBLIABLE", whatsapp: "", apiBase: "/api" };
