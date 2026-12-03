// $ npm install dns2
// $ node app.js

const dns = require("dns2");
const { createDNSUdpServer, createDNSTcpServer } = require("./dns-server.js");

const host = "127.0.0.1";
const port = 5053;
const DOH_URLS = [
  "https://1.1.1.1/dns-query",
  "https://8.8.8.8/dns-query",
];

const cache = new Map();
const MAX_CACHE_SIZE = 1000;

function getCacheKey(packet) {
  const q = packet.questions && packet.questions[0];
  if (!q) return null;
  return `${q.type}:${q.class}:${String(q.name).toLowerCase()}`;
}

function getCachedBuffer(key, txId) {
  const entry = cache.get(key);
  if (!entry) return null;
  if (Date.now() > entry.expiresAt) {
    cache.delete(key);
    return null;
  }
  const buf = Buffer.from(entry.buffer);
  buf.writeUInt16BE(txId, 0);
  return buf;
}

function setCachedBuffer(key, parsedResponse) {
  if (!key || !parsedResponse.answers || parsedResponse.answers.length === 0) return;
  const minTtl = Math.min(
    ...parsedResponse.answers.map((a) => (typeof a.ttl === "number" && a.ttl > 0 ? a.ttl : 60))
  );
  const ttlMs = Math.min(Math.max(minTtl, 10), 300) * 1000;

  if (cache.size >= MAX_CACHE_SIZE) {
    const firstKey = cache.keys().next().value;
    if (firstKey) cache.delete(firstKey);
  }

  cache.set(key, {
    buffer: parsedResponse.toBuffer(),
    expiresAt: Date.now() + ttlMs,
  });
}

async function querySingleDoH(url, rawBuffer) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 4000);

  try {
    const res = await fetch(url, {
      method: "POST",
      headers: {
        "Content-Type": "application/dns-message",
        "Accept": "application/dns-message",
      },
      body: rawBuffer,
      signal: controller.signal,
    });

    if (!res.ok) {
      throw new Error(`HTTP ${res.status}`);
    }

    const arrayBuffer = await res.arrayBuffer();
    return Buffer.from(arrayBuffer);
  } finally {
    clearTimeout(timer);
  }
}

async function queryDoHWithFallback(rawBuffer) {
  let lastError;
  for (const url of DOH_URLS) {
    try {
      return await querySingleDoH(url, rawBuffer);
    } catch (err) {
      lastError = new Error(`${url} -> ${err.message}`);
    }
  }
  throw lastError || new Error("All DoH upstreams failed");
}

const requestHandler = async function (request, send) {
  const cacheKey = getCacheKey(request);
  const txId = request.header.id;

  if (cacheKey) {
    const cachedBuf = getCachedBuffer(cacheKey, txId);
    if (cachedBuf) {
      await send(dns.Packet.parse(cachedBuf));
      return;
    }
  }

  try {
    const reqBuffer = request.toBuffer();
    const dohBuffer = await queryDoHWithFallback(reqBuffer);
    const response = dns.Packet.parse(dohBuffer);
    setCachedBuffer(cacheKey, response);
    await send(response);
  } catch (err) {
    console.error({ msg: "DoH forward failed", err: err.message });
    const fallback = new dns.Packet(request);
    fallback.header.qr = 1;
    fallback.header.rcode = 2; // SERVFAIL
    await send(fallback);
  }
};

createDNSUdpServer(requestHandler)
  .listen(port, host, () => {
    console.log({ msg: "DoH DNS server listening", protocol: "udp", host, port, upstreams: DOH_URLS });
  })
  .on("error", (err) => {
    console.error({ msg: "DNS server error", protocol: "udp", err });
  });

createDNSTcpServer(requestHandler)
  .listen(port, host, () => {
    console.log({ msg: "DoH DNS server listening", protocol: "tcp", host, port, upstreams: DOH_URLS });
  })
  .on("error", (err) => {
    console.error({ msg: "DNS server error", protocol: "tcp", err });
  });
