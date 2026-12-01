# Nous Deux

L'appli de couple : agenda à deux, check-in, tâches, jeux, trends, souvenirs, capsules et soirée hot.

- `index.html` : l'appli (une seule page, installable sur l'écran d'accueil)
- `config.js` : adresse du projet Supabase et clé publique « anon »
- `supabase.sql` : la base de données (à exécuter une fois dans Supabase > SQL Editor)
- `sw.js`, `manifest.webmanifest`, `icons/` : installation comme une appli

Connexion sans e-mail : un code de couple, un prénom et un code secret à 4 chiffres.
Les données de chaque couple ne sont lisibles que par lui, via les fonctions de `supabase.sql`.
