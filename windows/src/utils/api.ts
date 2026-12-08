export async function engineGet<T>(baseUrl: string, path: string): Promise<T> {
  const resp = await fetch(`${baseUrl}${path}`);
  const data = await resp.json();
  if (!resp.ok) throw new Error(data.error || `HTTP ${resp.status}`);
  return data as T;
}

export async function enginePost<T>(
  baseUrl: string,
  path: string,
  body: Record<string, unknown>
): Promise<T> {
  const resp = await fetch(`${baseUrl}${path}`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(body)
  });
  const data = await resp.json();
  if (!resp.ok) throw new Error(data.error || `HTTP ${resp.status}`);
  return data as T;
}
