// Email and password sign-in through Supabase Auth. Accounts are created by the owner.
let url, key, saved;
const KEY = 'hy_auth';

export function setup(u, k) {
  url = u; key = k;
  try { saved = JSON.parse(localStorage.getItem(KEY)); } catch { saved = null; }
}
function keep(data) {
  saved = data && { access: data.access_token, refresh: data.refresh_token, expires: Date.now() + data.expires_in * 1000 };
  try { saved ? localStorage.setItem(KEY, JSON.stringify(saved)) : localStorage.removeItem(KEY); } catch { /* private mode */ }
}
async function call(path, body, token) {
  const res = await fetch(`${url}/auth/v1/${path}`, {
    method: 'POST',
    headers: { apikey: key, 'Content-Type': 'application/json', ...(token && { Authorization: `Bearer ${token}` }) },
    body: JSON.stringify(body),
  });
  const data = await res.json().catch(() => null);
  if (!res.ok) throw Object.assign(new Error(data?.error_description || data?.msg || 'Sign-in failed'), { status: res.status });
  return data;
}
export const signedIn = () => Boolean(saved);
export async function signIn(email, password) { keep(await call('token?grant_type=password', { email, password })); }
// Returns false when the project asks people to confirm their email first.
export async function signUp(email, password) {
  const data = await call('signup', { email, password });
  if (!data.access_token) return false;
  keep(data);
  return true;
}
export async function signOut() {
  const token = saved?.access;
  keep(null);
  if (token) await call('logout?scope=local', {}, token).catch(() => {});
}
// A valid access token, refreshed when it is about to run out; null when signed out.
export async function token() {
  if (!saved) return null;
  if (Date.now() > saved.expires - 60_000) {
    try { keep(await call('token?grant_type=refresh_token', { refresh_token: saved.refresh })); }
    catch (e) {
      if (e.status >= 400 && e.status < 500) { keep(null); throw new Error('Your sign-in ended. Sign in again.'); }
      throw e;
    }
  }
  return saved.access;
}
