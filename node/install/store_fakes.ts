// Loopback stand-ins for S3 and Azure Blob, for objectstore.test.ts: the
// TypeScript form of python/tests/objectstore_fakes.py, which the Python
// package's installed test reads.
//
// FakeS3 and FakeAzure are HTTP/1.1 servers of node:http on 127.0.0.1, on a
// port the kernel picks (port 0), in the test's own process: the library runs
// a session's calls on a native thread of its own, so the event loop serves
// the requests while a call waits for them. A test gives a source the fake's
// `endpoint` (`http://127.0.0.1:<port>`), which the library reads in
// plaintext and addresses by path. Each keeps its objects in memory and
// answers what a reader of Parquet sends: a HEAD, a GET of the whole object
// or of a range (`bytes=a-b`, `bytes=a-`, and for S3 the suffix `bytes=-n`),
// and a listing (S3's ListObjectsV2, Azure's List Blobs) with a prefix. Every
// answer closes its connection; any other method is 405.
//
// Each checks the request's credential the way its service does, so a read
// succeeds only with the right secret:
// - FakeS3(keyId, secret, region) verifies the AWS Signature Version 4 of
//   every request: the access key id and the scope's region, then the
//   signature over the canonical request (method, path as sent, the sorted
//   re-encoded query, the signed headers, the payload hash of
//   `x-amz-content-sha256`), with the signing key derived from `secret`.
// - FakeAzure(account, { key }) verifies the Shared Key signature (the twelve
//   standard header lines, the `x-ms-*` headers, and the canonicalized
//   resource of a path-style request, with the account before the path or
//   without it); FakeAzure(account, { sas }) requires every parameter of the
//   SAS in the query, with its value, and no Authorization header.
//
// A refused request is answered 403 with the service's error code, and
// `refusals` holds [code, why] for it. `requests` holds every request's head
// as received, so a test can check that no secret reached the store.

import { createHash, createHmac, timingSafeEqual } from "node:crypto";
import { createServer, type IncomingMessage, type Server, type ServerResponse } from "node:http";
import type { AddressInfo } from "node:net";

const EMPTY_SHA256 = createHash("sha256").update("").digest("hex");

/** One request as the fake received it: headers by lower-case name, and the head as one text. */
export interface Request {
  readonly method: string;
  readonly path: string;
  readonly query: string;
  readonly headers: Readonly<Record<string, string>>;
  readonly head: string;
}

type Answer = [status: number, headers: [string, string][], body: Buffer];

/** The query's parameters, decoded, in order; `+` stays `+`. */
function params(query: string): [string, string][] {
  return query === "" ? [] : query.split("&").map((part) => {
    const eq = part.indexOf("=");
    const [k, v] = eq < 0 ? [part, ""] : [part.slice(0, eq), part.slice(eq + 1)];
    return [decodeURIComponent(k), decodeURIComponent(v)];
  });
}

/** RFC 3986 encoding: every byte but the unreserved ones, in upper-case hex. */
function encode(s: string): string {
  return encodeURIComponent(s).replace(/[!'()*]/g, (c) => "%" + c.charCodeAt(0).toString(16).toUpperCase());
}

function escapeXml(s: string): string {
  return s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
}

function md5(body: Buffer): string {
  return createHash("md5").update(body).digest("hex");
}

function same(a: string, b: string): boolean {
  const x = Buffer.from(a);
  const y = Buffer.from(b);
  return x.length === y.length && timingSafeEqual(x, y);
}

/** [first, last] of the bytes `spec` asks for, the whole object when it is undefined, or null when it cannot be satisfied. */
function range(spec: string | undefined, size: number, suffix: boolean): [number, number] | null {
  if (spec === undefined) {
    return [0, size - 1];
  }
  const m = /^bytes=(\d*)-(\d*)$/.exec(spec);
  if (m === null) {
    return null;
  }
  const [, first, last] = m as unknown as [string, string, string];
  if (first === "") {
    return !suffix || last === "" || size === 0 ? null : [Math.max(0, size - Number(last)), size - 1];
  }
  const a = Number(first);
  const b = last === "" ? size - 1 : Math.min(Number(last), size - 1);
  return a >= size || b < a ? null : [a, b];
}

/** The server, the objects (`<bucket>/<key>` -> bytes) and what was received; a subclass answers. */
abstract class Fake {
  readonly objects = new Map<string, Buffer>();
  readonly requests: Request[] = [];
  readonly refusals: [string, string][] = [];
  endpoint = "";
  readonly #server: Server;
  protected abstract readonly notFound: string;
  protected abstract readonly suffixRanges: boolean;

  constructor() {
    this.#server = createServer((req, res) => this.#serve(req, res));
  }

  /** Listens on 127.0.0.1, port 0, and sets `endpoint`. */
  async start(): Promise<this> {
    await new Promise<void>((resolve) => this.#server.listen(0, "127.0.0.1", resolve));
    this.endpoint = `http://127.0.0.1:${(this.#server.address() as AddressInfo).port}`;
    return this;
  }

  put(bucket: string, key: string, body: Buffer): void {
    this.objects.set(`${bucket}/${key}`, body);
  }

  async [Symbol.asyncDispose](): Promise<void> {
    this.#server.closeAllConnections();
    await new Promise((resolve) => this.#server.close(resolve));
  }

  protected abstract answer(req: Request): Answer;

  protected refuse(status: number, code: string, why: string): Answer {
    this.refusals.push([code, why]);
    return this.error(status, code);
  }

  protected error(status: number, code: string): Answer {
    const body = `<?xml version="1.0" encoding="utf-8"?><Error><Code>${code}</Code><Message>fake</Message></Error>`;
    return [status, [["Content-Type", "application/xml"], ["x-ms-error-code", code]], Buffer.from(body)];
  }

  protected object(req: Request, name: string): Answer {
    const body = this.objects.get(name);
    if (body === undefined) {
      return this.error(404, this.notFound);
    }
    const etag: [string, string][] = [["ETag", `"${md5(body)}"`]];
    if (req.method === "HEAD") {
      return [200, etag, body];
    }
    const spec = req.headers["x-ms-range"] ?? req.headers["range"];
    const span = range(spec, body.length, this.suffixRanges);
    if (span === null) {
      return this.error(416, "InvalidRange");
    }
    if (spec === undefined) {
      return [200, etag, body];
    }
    const [first, last] = span;
    return [206, [...etag, ["Content-Range", `bytes ${first}-${last}/${body.length}`]], body.subarray(first, last + 1)];
  }

  #serve(req: IncomingMessage, res: ServerResponse): void {
    const url = req.url ?? "/";
    const q = url.indexOf("?");
    const headers: Record<string, string> = {};
    for (let i = 0; i < req.rawHeaders.length; i += 2) {
      headers[(req.rawHeaders[i] as string).toLowerCase()] = req.rawHeaders[i + 1] as string;
    }
    const head = `${req.method} ${url} HTTP/${req.httpVersion}\r\n` + req.rawHeaders.join("\r\n");
    const r: Request = { method: req.method ?? "", path: q < 0 ? url : url.slice(0, q), query: q < 0 ? "" : url.slice(q + 1), headers, head };
    this.requests.push(r);
    const [status, extra, body] = r.method === "GET" || r.method === "HEAD" ? this.answer(r) : this.error(405, "MethodNotAllowed");
    req.resume();
    res.writeHead(status, [...extra, ["Content-Length", String(body.length)], ["Connection", "close"]].flat());
    res.end(r.method === "HEAD" ? undefined : body);
  }
}

/** S3, path-style, for one access key. */
export class FakeS3 extends Fake {
  protected readonly notFound = "NoSuchKey";
  protected readonly suffixRanges = true;
  readonly #keyId: string;
  readonly #secret: string;
  readonly #region: string;

  constructor(keyId: string, secret: string, region: string) {
    super();
    this.#keyId = keyId;
    this.#secret = secret;
    this.#region = region;
  }

  protected answer(req: Request): Answer {
    const refused = this.#checkSignature(req);
    if (refused !== null) {
      return this.refuse(403, ...refused);
    }
    const path = decodeURIComponent(req.path.slice(1));
    const slash = path.indexOf("/");
    const [bucket, key] = slash < 0 ? [path, ""] : [path.slice(0, slash), path.slice(slash + 1)];
    const p = new Map(params(req.query));
    if (key === "" && p.get("list-type") === "2" && req.method === "GET") {
      return this.#list(bucket, p);
    }
    return this.object(req, `${bucket}/${key}`);
  }

  #checkSignature(req: Request): [string, string] | null {
    const auth = req.headers["authorization"] ?? "";
    const algorithm = "AWS4-HMAC-SHA256 ";
    if (!auth.startsWith(algorithm)) {
      return ["AccessDenied", "the request is not signed with SigV4"];
    }
    const parts = new Map(auth.slice(algorithm.length).split(",").map((item) => {
      const [k, ...v] = item.trim().split("=");
      return [k as string, v.join("=")];
    }));
    const scope = (parts.get("Credential") ?? "").split("/");
    if (scope.length !== 5 || scope[0] !== this.#keyId) {
      return ["InvalidAccessKeyId", "the credential names another access key id"];
    }
    if (scope.slice(2).join("/") !== `${this.#region}/s3/aws4_request`) {
      return ["AuthorizationHeaderMalformed", "the credential scope is " + scope.slice(1).join("/")];
    }
    const signed = parts.get("SignedHeaders") ?? "";
    const query = params(req.query).map(([k, v]) => [encode(k), encode(v)] as const).sort(([a, x], [b, y]) => (a < b ? -1 : a > b ? 1 : x < y ? -1 : x > y ? 1 : 0));
    const canonical = [
      req.method,
      req.path,
      query.map(([k, v]) => `${k}=${v}`).join("&"),
      signed.split(";").map((h) => `${h}:${(req.headers[h] ?? "").split(/\s+/).filter(Boolean).join(" ")}\n`).join(""),
      signed,
      req.headers["x-amz-content-sha256"] ?? EMPTY_SHA256,
    ].join("\n");
    const toSign = ["AWS4-HMAC-SHA256", req.headers["x-amz-date"] ?? "", scope.slice(1).join("/"), createHash("sha256").update(canonical).digest("hex")].join("\n");
    let key: Buffer = Buffer.from("AWS4" + this.#secret);
    for (const part of scope.slice(1)) {
      key = createHmac("sha256", key).update(part).digest();
    }
    const want = createHmac("sha256", key).update(toSign).digest("hex");
    return same(want, parts.get("Signature") ?? "") ? null : ["SignatureDoesNotMatch", `the fake signed:\n${toSign}\nover:\n${canonical}`];
  }

  #list(bucket: string, p: Map<string, string>): Answer {
    const prefix = p.get("prefix") ?? "";
    const delimiter = p.get("delimiter") ?? "";
    const after = p.get("continuation-token") ?? p.get("start-after") ?? "";
    const maxKeys = Number(p.get("max-keys") ?? "1000");
    const entries: string[] = [];
    const groups = new Set<string>();
    let count = 0;
    let truncated = false;
    let last = "";
    for (const name of [...this.objects.keys()].sort()) {
      const key = name.slice(bucket.length + 1);
      if (!name.startsWith(`${bucket}/${prefix}`) || (after !== "" && key <= after)) {
        continue;
      }
      const rest = key.slice(prefix.length);
      const d = delimiter === "" ? -1 : rest.indexOf(delimiter);
      const group = d < 0 ? "" : prefix + rest.slice(0, d + delimiter.length);
      if (group !== "" && groups.has(group)) {
        last = key;
        continue;
      }
      if (count === maxKeys) {
        truncated = true;
        break;
      }
      count += 1;
      last = key;
      if (group !== "") {
        groups.add(group);
        entries.push(`<CommonPrefixes><Prefix>${escapeXml(group)}</Prefix></CommonPrefixes>`);
      } else {
        const body = this.objects.get(name) as Buffer;
        entries.push(`<Contents><Key>${escapeXml(key)}</Key><Size>${body.length}</Size><ETag>"${md5(body)}"</ETag></Contents>`);
      }
    }
    const xml =
      '<?xml version="1.0" encoding="UTF-8"?><ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">' +
      `<Name>${escapeXml(bucket)}</Name><Prefix>${escapeXml(prefix)}</Prefix><KeyCount>${count}</KeyCount><MaxKeys>${maxKeys}</MaxKeys>` +
      `<IsTruncated>${truncated}</IsTruncated>${entries.join("")}` +
      (truncated ? `<NextContinuationToken>${escapeXml(last)}</NextContinuationToken>` : "") +
      "</ListBucketResult>";
    return [200, [["Content-Type", "application/xml"]], Buffer.from(xml)];
  }
}

/** Azure Blob, path-style (`/<account>/<container>/<blob>`), for one account read with its Shared Key (base64) or a SAS. */
export class FakeAzure extends Fake {
  protected readonly notFound = "BlobNotFound";
  protected readonly suffixRanges = false;
  readonly #account: string;
  readonly #key: string | undefined;
  readonly #sas: [string, string][] | undefined;

  constructor(account: string, auth: { key: string } | { sas: string }) {
    super();
    this.#account = account;
    this.#key = "key" in auth ? auth.key : undefined;
    this.#sas = "sas" in auth ? params(auth.sas) : undefined;
  }

  protected answer(req: Request): Answer {
    const refused = this.#checkAuth(req);
    if (refused !== null) {
      return this.refuse(403, ...refused);
    }
    const [account, container = "", ...blob] = decodeURIComponent(req.path.slice(1)).split("/");
    if (account !== this.#account) {
      return this.refuse(403, "InvalidUri", `the path names account ${account}`);
    }
    const p = new Map(params(req.query));
    if (blob.length === 0 && p.get("comp") === "list" && req.method === "GET") {
      return this.#list(container, p.get("prefix") ?? "");
    }
    return this.object(req, `${container}/${blob.join("/")}`);
  }

  #checkAuth(req: Request): [string, string] | null {
    const auth = req.headers["authorization"];
    if (this.#sas !== undefined) {
      if (auth !== undefined) {
        return ["AuthenticationFailed", "a SAS request carries an Authorization header"];
      }
      const got = params(req.query).map(([k, v]) => `${k}=${v}`);
      const missing = this.#sas.filter(([k, v]) => !got.includes(`${k}=${v}`)).map(([k]) => k);
      return missing.length > 0 ? ["AuthenticationFailed", `the query lacks the SAS parameters ${missing.join(",")}`] : null;
    }
    const prefix = `SharedKey ${this.#account}:`;
    if (auth === undefined || !auth.startsWith(prefix)) {
      return ["AuthenticationFailed", "the request is not signed with the account's Shared Key"];
    }
    const h = req.headers;
    const length = h["content-length"] ?? "";
    const lines = [
      req.method,
      h["content-encoding"] ?? "",
      h["content-language"] ?? "",
      length === "0" ? "" : length,
      h["content-md5"] ?? "",
      h["content-type"] ?? "",
      "x-ms-date" in h ? "" : (h["date"] ?? ""),
      h["if-modified-since"] ?? "",
      h["if-match"] ?? "",
      h["if-none-match"] ?? "",
      h["if-unmodified-since"] ?? "",
      h["range"] ?? "",
    ];
    const headers = Object.keys(h).filter((k) => k.startsWith("x-ms-")).sort().map((k) => `${k}:${(h[k] as string).trim()}\n`).join("");
    const grouped = new Map<string, string[]>();
    for (const [k, v] of params(req.query)) {
      grouped.set(k.toLowerCase(), [...(grouped.get(k.toLowerCase()) ?? []), v]);
    }
    const query = [...grouped.keys()].sort().map((k) => `\n${k}:${(grouped.get(k) as string[]).sort().join(",")}`).join("");
    const withoutAccount = req.path.startsWith(`/${this.#account}/`) ? req.path.slice(this.#account.length + 1) : "";
    const secret = Buffer.from(this.#key as string, "base64");
    const tried: string[] = [];
    for (const path of [req.path, withoutAccount].filter(Boolean)) {
      const toSign = `${lines.join("\n")}\n${headers}/${this.#account}${path}${query}`;
      if (same(createHmac("sha256", secret).update(toSign).digest("base64"), auth.slice(prefix.length))) {
        return null;
      }
      tried.push(toSign);
    }
    return ["AuthenticationFailed", `the fake signed:\n${tried.join("\n--- or:\n")}`];
  }

  #list(container: string, prefix: string): Answer {
    const blobs = [...this.objects.keys()].sort().filter((name) => name.startsWith(`${container}/${prefix}`)).map((name) => {
      const body = this.objects.get(name) as Buffer;
      return `<Blob><Name>${escapeXml(name.slice(container.length + 1))}</Name><Properties><Content-Length>${body.length}</Content-Length>` +
        `<Etag>"${md5(body)}"</Etag><BlobType>BlockBlob</BlobType></Properties></Blob>`;
    });
    const xml =
      `<?xml version="1.0" encoding="utf-8"?><EnumerationResults ContainerName="${escapeXml(container)}">` +
      `<Prefix>${escapeXml(prefix)}</Prefix><Blobs>${blobs.join("")}</Blobs><NextMarker /></EnumerationResults>`;
    return [200, [["Content-Type", "application/xml"]], Buffer.from(xml)];
  }
}
