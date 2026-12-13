// Gives the page the public Supabase settings (set as environment variables in Vercel).
module.exports = (req, res) => res.status(200).json({ url: process.env.SUPABASE_URL || '', anonKey: process.env.SUPABASE_ANON_KEY || '' });
