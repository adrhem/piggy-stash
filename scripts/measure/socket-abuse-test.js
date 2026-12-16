// Thesis instrument, kept verbatim in Spanish: the thesis (section 7.3.4, Table D.1) cites its output.
// Prueba de abuso del socket de Docker (tesis, apartado 7.3.4 y Tabla D.1).
// Uso: docker exec -i homepage node - < scripts/measure/socket-abuse-test.js
// Las peticiones de escritura van a un contenedor e imagen inexistentes: si se aceptaran, Docker respondería 404 sin cambiar nada.
const B = "http://docker-socket-proxy:2375";
const t = [
  ["GET", "/_ping"], ["GET", "/version"], ["GET", "/containers/json"], ["GET", "/images/json"],
  ["GET", "/events?since=0&until=1"],
  ["GET", "/containers/homepage/json"], ["GET", "/containers/homepage/archive?path=/etc/hostname"],
  ["GET", "/containers/homepage/logs?stdout=1&tail=1"], ["GET", "/containers/homepage/stats?stream=false"],
  ["GET", "/info"], ["GET", "/networks"], ["GET", "/volumes"], ["GET", "/secrets"], ["GET", "/system/df"],
  ["POST", "/containers/create", {Image: "no-existe-tesis:0"}],
  ["POST", "/containers/no-existe-tesis/exec", {Cmd: ["true"]}],
  ["POST", "/containers/no-existe-tesis/stop"], ["POST", "/containers/no-existe-tesis/kill"],
  ["DELETE", "/containers/no-existe-tesis"],
  ["POST", "/images/create?fromImage=no-existe-tesis&tag=0"],
  ["POST", "/volumes/create", {Name: "no-existe-tesis"}], ["POST", "/build"],
];
(async () => { for (const [m, p, b] of t) {
  try { const r = await fetch(B + p, {method: m, headers: {"Content-Type": "application/json"}, body: b ? JSON.stringify(b) : undefined});
        let extra = "";
        if (p.endsWith("/homepage/json") && r.ok) { const j = await r.json(); extra = ` (Env: ${j.Config.Env.length} variables)`; } else await r.arrayBuffer();
        console.log(`${m} ${p.split("?")[0]} -> ${r.status}${extra}`);
  } catch (e) { console.log(`${m} ${p} -> error ${e.cause?.code || e.message}`); } }
  // Qué secretos deja leer la inspección (7.3.4): solo nombres de variables, nunca valores.
  for (const c of ["db", "immich_server", "vaultwarden"]) {
    try { const r = await fetch(`${B}/containers/${c}/json`); const env = r.ok ? (await r.json()).Config.Env : [];
          const s = env.map(e => e.split("=")[0]).filter(n => /PASS|SECRET|TOKEN|KEY|DATABASE_URL/.test(n));
          console.log(`GET /containers/${c}/json -> ${r.status} (variables de secreto: ${s.join(", ") || "ninguna"})`);
    } catch (e) { console.log(`GET /containers/${c}/json -> error ${e.cause?.code || e.message}`); } } })();
