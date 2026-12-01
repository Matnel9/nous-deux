// Nous Deux : envoie une notification à l'autre membre du couple.
// Les clés de notification (VAPID) sont créées au premier appel et gardées dans la base :
// aucune clé secrète à copier à la main.
import webpush from "npm:web-push@3.6.7";
import { createClient } from "npm:@supabase/supabase-js@2.45.4";

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...CORS, "Content-Type": "application/json" } });

// Textes fixes côté serveur : rien d'intime n'apparaît sur l'écran verrouillé.
const TEXT: Record<string, (n: string) => string> = {
  thumb: n => `${n} pense à toi 💛`,
  hot: n => `${n} t'a envoyé une carte secrète`,
  capsule: n => `${n} a scellé une capsule pour vous`,
  moment: n => `${n} a prévu un moment à deux`,
  souvenir: n => `${n} a ajouté sa version d'un souvenir`,
  checkin: n => `${n} a fait son check-in de la semaine`,
  envies: n => `${n} a répondu à « Nos envies »`,
  bon: n => `${n} t'a offert un bon`,
  pari: n => `${n} a lancé un pari`,
  tache: n => `${n} t'a confié une tâche`,
  mot: n => `${n} a fini le mot du jour. À toi !`,
  joined: n => `${n} a rejoint votre couple 🎉`,
  duel: n => `${n} t'a lancé un duel à distance 🎲`,
  duelAns: n => `${n} a répondu à votre duel, viens voir !`,
  daily: n => `${n} a fait le défi du jour. À toi !`,
  dailyDone: n => `${n} a fini le défi du jour : vos réponses sont dévoilées`,
  capOpened: n => `${n} a ouvert ta capsule 💌`,
  draw: n => `${n} t'a envoyé un dessin à deviner ✏️`,
  drawGuess: n => `${n} a deviné ton dessin, viens voir !`,
  paint: n => `${n} t'a dessiné·e ! À ton tour de faire son portrait`,
  paintDone: n => `${n} a fini son portrait : vos dessins sont dévoilés`,
  mash: n => `${n} a tiré votre soirée au sort 🎲`,
};

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  try {
    const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
    const body = await req.json().catch(() => ({}));
    const kind = String(body.kind || "");

    let { data: cfg } = await admin.from("push_config").select("public_key, private_key").eq("id", 1).maybeSingle();
    if (!cfg) {
      const k = webpush.generateVAPIDKeys();
      await admin.from("push_config").upsert({ id: 1, public_key: k.publicKey, private_key: k.privateKey });
      ({ data: cfg } = await admin.from("push_config").select("public_key, private_key").eq("id", 1).single());
    }
    if (kind === "vapid") return json({ key: cfg!.public_key });

    const jwt = (req.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "");
    const { data: who } = await admin.auth.getUser(jwt);
    if (!who?.user) return json({ error: "auth" }, 401);
    const { data: m } = await admin.from("members").select("couple_id, slot").eq("user_id", who.user.id).maybeSingle();
    if (!m) return json({ error: "no_couple" }, 403);

    if (kind === "subscribe") {
      const sub = body.sub;
      if (!sub?.endpoint || !/^https:\/\//.test(sub.endpoint)) return json({ error: "sub" }, 400);
      await admin.from("push_subs").upsert({ endpoint: sub.endpoint, sub, user_id: who.user.id, couple_id: m.couple_id, slot: m.slot });
      return json({ ok: true });
    }
    if (kind === "unsubscribe") {
      await admin.from("push_subs").delete().eq("user_id", who.user.id).eq("endpoint", String(body.endpoint || ""));
      return json({ ok: true });
    }
    if (!TEXT[kind]) return json({ error: "kind" }, 400);

    // anti-spam : 3 notifications du même type par minute au plus
    const since = new Date(Date.now() - 60_000).toISOString();
    const { count } = await admin.from("push_log").select("*", { count: "exact", head: true })
      .eq("user_id", who.user.id).eq("kind", kind).gte("at", since);
    if ((count ?? 0) >= 3) return json({ sent: 0, limited: true });
    await admin.from("push_log").insert({ user_id: who.user.id, kind });

    const { data: me } = await admin.from("profiles").select("name").eq("couple_id", m.couple_id).eq("slot", m.slot).maybeSingle();
    const { data: subs } = await admin.from("push_subs").select("endpoint, sub").eq("couple_id", m.couple_id).eq("slot", 1 - m.slot);
    webpush.setVapidDetails("https://matnel9.github.io/nous-deux/", cfg!.public_key, cfg!.private_key);
    const payload = JSON.stringify({ title: "Nous Deux", body: TEXT[kind](me?.name || "Ta moitié"), tag: kind });
    let sent = 0;
    for (const s of subs || []) {
      try { await webpush.sendNotification(s.sub, payload, { TTL: 86400 }); sent++; }
      catch (e) { const c = (e as { statusCode?: number }).statusCode; if (c === 404 || c === 410) await admin.from("push_subs").delete().eq("endpoint", s.endpoint); }
    }
    return json({ sent });
  } catch (e) {
    return json({ error: String(e) }, 500);
  }
});
