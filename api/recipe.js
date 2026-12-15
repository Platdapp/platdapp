// Vercel serverless function: POST /api/recipe  { "input": "<link or pasted text>" }
// Fetches the page, pulls out the recipe material, and asks Claude for a structured card.
const MODEL = process.env.CLAUDE_MODEL || 'claude-sonnet-5-5';

const PROMPT = `You turn cooking content into a recipe card. The material below is either text fetched from a recipe page or video page (possibly with its description or transcript), or text the person pasted. Reply with JSON only, no markdown: {"notRecipe":false,"title":"","summary":"one appetizing sentence","time":"like 30 min, or empty","servings":"or empty","cuisine":"or empty","tags":["2 to 5 lowercase tags"],"ingredients":["quantity and item"],"steps":["short imperative step"],"complete":true}. Use only what the material contains: never invent ingredients or steps. Set complete to false if the material has no real ingredients or steps. If it is not about food, return {"notRecipe":true}. Material:\n`;

// Basic guard against the function being used to reach private addresses.
function isBlocked(host) {
  return /^(localhost$|127\.|10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.|169\.254\.|0\.|\[)/.test(host) ||
    host.endsWith('.local') || host.endsWith('.internal');
}

function summarize(html) {
  const meta = (n) => (html.match(new RegExp(`<meta[^>]+(?:property|name)=["']${n}["'][^>]+content=["']([^"']*)`, 'i')) || [])[1] || '';
  const ld = [...html.matchAll(/<script[^>]+application\/ld\+json[^>]*>([\s\S]*?)<\/script>/gi)]
    .map((m) => m[1]).filter((s) => /"Recipe"/.test(s)).join('\n');
  let video = '';
  const yt = (html.match(/"shortDescription":"((?:[^"\\]|\\.)*)"/) || [])[1];
  if (yt) { try { video = JSON.parse('"' + yt + '"'); } catch (e) {} }
  const text = html.replace(/<(script|style|noscript)[\s\S]*?<\/\1>/gi, ' ')
    .replace(/<[^>]+>/g, ' ').replace(/\s+/g, ' ');
  return [
    'Title: ' + meta('og:title'),
    'Description: ' + meta('og:description'),
    video && 'Video description: ' + video.slice(0, 6000),
    ld && 'Structured recipe data: ' + ld.slice(0, 15000),
    'Page text: ' + text.slice(0, 12000),
  ].filter(Boolean).join('\n');
}

// Reads the captions track YouTube lists on the watch page, if there is one.
async function youtubeTranscript(html) {
  try {
    const m = html.match(/"captionTracks":(\[.*?\])/);
    if (!m) return '';
    const tracks = JSON.parse(m[1]);
    const t = tracks.find((x) => /^en/.test(x.languageCode)) || tracks[0];
    if (!t) return '';
    const r = await fetch(t.baseUrl + '&fmt=json3', { signal: AbortSignal.timeout(6000) });
    const j = await r.json();
    return (j.events || []).flatMap((e) => (e.segs || []).map((s) => s.utf8)).join(' ').replace(/\s+/g, ' ').slice(0, 20000);
  } catch (e) { return ''; }
}

async function authed(req) {
  const tok = (req.headers.authorization || '').replace(/^Bearer /, '');
  if (!tok || !process.env.SUPABASE_URL) return false;
  const r = await fetch(process.env.SUPABASE_URL + '/auth/v1/user', { headers: { authorization: 'Bearer ' + tok, apikey: process.env.SUPABASE_ANON_KEY || '' } });
  return r.ok;
}

module.exports = async (req, res) => {
  if (req.method !== 'POST') return res.status(405).json({ error: 'POST only' });
  if (!(await authed(req))) return res.status(401).json({ error: 'Sign in first' });
  const input = String((req.body && req.body.input) || '').trim().slice(0, 6000);
  if (!input) return res.status(400).json({ error: 'Nothing to read' });
  try {
    let material = input;
    if (/^https?:\/\/\S+$/i.test(input)) {
      const u = new URL(input);
      if (isBlocked(u.hostname)) return res.status(400).json({ error: 'That address is not allowed' });
      const page = await fetch(u, {
        headers: { 'user-agent': 'Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1', accept: 'text/html,application/xhtml+xml', 'accept-language': 'en-US,en;q=0.9' },
        redirect: 'follow',
        signal: AbortSignal.timeout(8000),
      });
      if (!page.ok) throw new Error([401, 403, 429].includes(page.status) ? 'That site blocks automated readers.' : 'That page returned error ' + page.status + '.');
      const html = (await page.text()).slice(0, 1500000);
      material = 'Source: ' + input + '\n' + summarize(html);
      console.log('fetched', u.hostname, html.length, 'chars of page');
      if (/youtube\.com|youtu\.be/.test(u.hostname)) {
        const tr = await youtubeTranscript(html);
        console.log('youtube transcript:', tr.length, 'chars');
        if (tr) material += '\nVideo transcript: ' + tr;
      }
    }
    const r = await fetch('https://api.anthropic.com/v1/messages', {
      method: 'POST',
      headers: { 'content-type': 'application/json', 'x-api-key': process.env.ANTHROPIC_API_KEY, 'anthropic-version': '2023-06-01' },
      body: JSON.stringify({ model: MODEL, max_tokens: 2000, messages: [{ role: 'user', content: PROMPT + material }] }),
    });
    const data = await r.json();
    if (!r.ok) throw new Error((data.error && data.error.message) || 'Claude API error');
    const out = (data.content && data.content[0] && data.content[0].text) || '';
    const found = out.match(/\{[\s\S]*\}/);
    return res.status(200).json(JSON.parse(found ? found[0] : out));
  } catch (e) {
    const msg = e.name === 'TimeoutError' ? 'That site took too long to answer.' : e instanceof SyntaxError ? 'Could not find a recipe on that page.' : String(e.message || e);
    console.error('recipe error:', msg);
    return res.status(502).json({ error: msg });
  }
};
