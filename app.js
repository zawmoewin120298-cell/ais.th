// $ npm install dns2
// $ node app.js

const dns = require("dns2");
const { createDNSUdpServer, createDNSTcpServer } = require("./dns-server.js");

const host = "127.0.0.1";
const port = 5053;
const DOH_URL = "https://1.1.1.1/dns-query";

async function queryDoH(rawBuffer) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 5000);

  try {
    const res = await fetch(DOH_URL, {
      method: "POST",
      headers: {
        "Content-Type": "application/dns-message",
        "Accept": "application/dns-message",
      },
      body: rawBuffer,
      signal: controller.signal,
    });

    if (!res.ok) {
      throw new Error(`DoH HTTP ${res.status}`);
    }

    const arrayBuffer = await res.arrayBuffer();
    return Buffer.from(arrayBuffer);
  } finally {
    clearTimeout(timer);
  }
}

const requestHandler = async function (request, send) {
  try {
    const reqBuffer = request.toBuffer();
    const dohBuffer = await queryDoH(reqBuffer);
    const response = dns.Packet.parse(dohBuffer);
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
    console.log({ msg: "DoH DNS server listening", protocol: "udp", host, port, doh: DOH_URL });
  })
  .on("error", (err) => {
    console.error({ msg: "DNS server error", protocol: "udp", err });
  });

createDNSTcpServer(requestHandler)
  .listen(port, host, () => {
    console.log({ msg: "DoH DNS server listening", protocol: "tcp", host, port, doh: DOH_URL });
  })
  .on("error", (err) => {
    console.error({ msg: "DNS server error", protocol: "tcp", err });
  });

