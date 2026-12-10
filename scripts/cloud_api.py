#!/usr/bin/env python3
"""Minimal Volcengine V4 OpenAPI client using Python standard library only."""
import datetime as dt
import hashlib
import hmac
import json
import os
import ssl
import urllib.error
import urllib.parse
import urllib.request


class APIError(RuntimeError):
    """Sanitized API error exposing only action, error code, and RequestId."""

    def __init__(self, action, code, request_id=None):
        self.code = str(code)
        super().__init__(f"{action}: {code}; RequestId={request_id or 'unavailable'}")


def _ssl_context():
    if os.path.exists("/etc/ssl/cert.pem"):
        return ssl.create_default_context(cafile="/etc/ssl/cert.pem")
    return ssl.create_default_context()


def _flatten_query_params(params, payload):
    merged = dict(params)
    for key, val in (payload or {}).items():
        if isinstance(val, list):
            for idx, item in enumerate(val, start=1):
                merged[f"{key}.{idx}"] = item
        elif val is not None:
            merged[key] = val
    return merged


def query(region, service, version, action, payload, host, method="POST", allow_empty=False):
    """Execute a signed Volcengine V4 OpenAPI request."""
    ak = os.environ.get("VOLCENGINE_ACCESS_KEY")
    sk = os.environ.get("VOLCENGINE_SECRET_KEY")
    if not ak or not sk:
        raise RuntimeError("Missing VOLCENGINE_ACCESS_KEY / VOLCENGINE_SECRET_KEY")

    params = {"Action": action, "Version": version}
    if method == "GET":
        params = _flatten_query_params(params, payload)
    qs = urllib.parse.urlencode(sorted(params.items()), quote_via=urllib.parse.quote)
    body = json.dumps(payload, separators=(",", ":")).encode() if method == "POST" else b""

    now = dt.datetime.now(dt.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    digest = hashlib.sha256(body).hexdigest()
    headers = {
        "content-type": "application/json",
        "host": host,
        "x-date": now,
        "x-content-sha256": digest,
    }
    sess = os.environ.get("VOLCENGINE_SESSION_TOKEN")
    if sess:
        headers["x-security-token"] = sess

    names = ";".join(sorted(headers))
    canonical_headers = "".join(f"{k}:{headers[k]}\n" for k in sorted(headers))
    canonical = "\n".join([method, "/", qs, canonical_headers, names, digest])
    scope = f"{now[:8]}/{region}/{service}/request"
    sign_text = "\n".join(["HMAC-SHA256", now, scope, hashlib.sha256(canonical.encode()).hexdigest()])

    key = sk.encode()
    for part in (now[:8], region, service, "request"):
        key = hmac.new(key, part.encode(), hashlib.sha256).digest()
    signature = hmac.new(key, sign_text.encode(), hashlib.sha256).hexdigest()
    headers["Authorization"] = f"HMAC-SHA256 Credential={ak}/{scope}, SignedHeaders={names}, Signature={signature}"

    request = urllib.request.Request(
        f"https://{host}/?{qs}",
        data=body if method == "POST" else None,
        headers=headers,
        method=method,
    )
    http_code = 200
    try:
        with urllib.request.urlopen(request, timeout=30, context=_ssl_context()) as response:
            result = json.load(response)
    except urllib.error.HTTPError as exc:
        http_code = exc.code
        try:
            result = json.loads(exc.read())
        except (ValueError, UnicodeError):
            raise APIError(action, f"HTTP-{http_code}") from None
    except (urllib.error.URLError, TimeoutError, OSError) as exc:
        raise APIError(action, f"Transport-{type(exc).__name__}") from None
    except (ValueError, UnicodeError):
        raise APIError(action, "MalformedJSON") from None

    if not isinstance(result, dict):
        raise APIError(action, "MalformedResponse")
    metadata = result.get("ResponseMetadata") or {}
    error = metadata.get("Error")
    if error or http_code >= 400:
        raise APIError(action, (error or {}).get("Code", f"HTTP-{http_code}"), metadata.get("RequestId"))
    if allow_empty and result.get("Result") is None:
        return {}
    if not isinstance(result.get("Result"), dict):
        raise APIError(action, "MissingResult", metadata.get("RequestId"))
    return result["Result"]


class VKE:
    """Regional VKE client supporting production/pre endpoints and ForwardKubernetesApi."""

    def __init__(self, config):
        self.region = config["region"]
        environment = config.get("environment", "production")
        if environment not in ("production", "pre"):
            raise RuntimeError("Unknown API environment")
        self.service = "vke_pre" if environment == "pre" else "vke"
        self.host = "open.volcengineapi.com" if environment == "pre" else f"vke.{self.region}.volcengineapi.com"
        self.cluster_id = config.get("cluster_id")

    def call(self, action, payload, allow_empty=False):
        return query(self.region, self.service, "2022-05-12", action, payload, self.host, allow_empty=allow_empty)

    def pages(self, action, filters=None):
        items = []
        for page in range(1, 1001):
            payload = {"PageNumber": page, "PageSize": 100}
            if filters:
                payload["Filter"] = filters
            result = self.call(action, payload)
            batch, total = result.get("Items"), result.get("TotalCount")
            if not isinstance(batch, list) or not all(isinstance(i, dict) for i in batch):
                raise RuntimeError(f"{action}: missing or malformed Items")
            items.extend(batch)
            if isinstance(total, int):
                if total < len(items) or (not batch and len(items) < total):
                    raise RuntimeError(f"{action}: inconsistent pagination")
                if len(items) == total:
                    return items
            elif len(batch) < 100:
                return items
        raise RuntimeError(f"{action}: pagination limit exceeded")

    def forward(self, path):
        result = self.call("ForwardKubernetesApi", {"ClusterId": self.cluster_id, "Method": "GET", "Path": path})
        if result.get("Code") != 200:
            clean_path = path.split("?")[0]
            raise RuntimeError(f"Kubernetes GET {clean_path}: HTTP {result.get('Code')}")
        body = result.get("Body")
        if isinstance(body, str):
            body = json.loads(body)
        if not isinstance(body, dict):
            raise RuntimeError("Kubernetes response is not an object")
        return body

    def k8s_list(self, base_path, extra_params=None):
        items = []
        cont = ""
        seen = set()
        for _ in range(1000):
            params = {"limit": 100}
            if cont:
                params["continue"] = cont
            if extra_params:
                params.update(extra_params)
            sep = "&" if "?" in base_path else "?"
            path = base_path + sep + urllib.parse.urlencode(params)
            result = self.forward(path)
            batch = result.get("items")
            if not isinstance(batch, list):
                raise RuntimeError(f"Missing Kubernetes items from {base_path}")
            items.extend(batch)
            cont = (result.get("metadata") or {}).get("continue", "")
            if not cont:
                return items
            if cont in seen:
                raise RuntimeError("Repeated Kubernetes pagination continue marker")
            seen.add(cont)
        raise RuntimeError("Kubernetes pagination limit exceeded")


def vpc(region, action, payload):
    return query(region, "vpc", "2020-04-01", action, payload, "vpc.volcengineapi.com", method="GET")


def ecs(region, action, payload):
    return query(region, "ecs", "2020-04-01", action, payload, "ecs.volcengineapi.com", method="GET")


def iam(action, payload, allow_empty=False):
    return query("cn-beijing", "iam", "2018-01-01", action, payload, "iam.volcengineapi.com", method="GET", allow_empty=allow_empty)


def tos_request(region, method="GET", bucket=None):
    """Execute a signed read-only Volcengine TOS REST API request (ListBuckets / HeadBucket)."""
    ak = os.environ.get("VOLCENGINE_ACCESS_KEY")
    sk = os.environ.get("VOLCENGINE_SECRET_KEY")
    if not ak or not sk:
        raise RuntimeError("Missing VOLCENGINE_ACCESS_KEY / VOLCENGINE_SECRET_KEY")

    host = f"{bucket}.tos-{region}.volces.com" if bucket else f"tos-{region}.volces.com"
    now = dt.datetime.now(dt.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    empty_sha256 = hashlib.sha256(b"").hexdigest()
    headers = {
        "host": host,
        "x-tos-content-sha256": empty_sha256,
        "x-tos-date": now,
    }
    sess = os.environ.get("VOLCENGINE_SESSION_TOKEN")
    if sess:
        headers["x-tos-security-token"] = sess

    names = ";".join(sorted(headers))
    canonical_headers = "".join(f"{k}:{headers[k]}\n" for k in sorted(headers))
    canonical = "\n".join([method, "/", "", canonical_headers, names, empty_sha256])
    scope = f"{now[:8]}/{region}/tos/request"
    sign_text = "\n".join(["TOS4-HMAC-SHA256", now, scope, hashlib.sha256(canonical.encode()).hexdigest()])

    key = sk.encode()
    for part in (now[:8], region, "tos", "request"):
        key = hmac.new(key, part.encode(), hashlib.sha256).digest()
    signature = hmac.new(key, sign_text.encode(), hashlib.sha256).hexdigest()
    headers["Authorization"] = f"TOS4-HMAC-SHA256 Credential={ak}/{scope}, SignedHeaders={names}, Signature={signature}"

    request = urllib.request.Request(f"https://{host}/", headers=headers, method=method)
    status = 200
    resp_headers = {}
    raw_body = b""
    try:
        with urllib.request.urlopen(request, timeout=30, context=_ssl_context()) as response:
            status = response.status
            resp_headers = {k.lower(): v for k, v in response.headers.items()}
            raw_body = response.read()
    except urllib.error.HTTPError as exc:
        status = exc.code
        resp_headers = {k.lower(): v for k, v in (exc.headers or {}).items()}
        raw_body = exc.read()
    except (urllib.error.URLError, TimeoutError, OSError) as exc:
        raise APIError(f"TOS-{method}", f"Transport-{type(exc).__name__}") from None

    body = None
    if raw_body:
        try:
            body = json.loads(raw_body.decode("utf-8"))
        except (ValueError, UnicodeError):
            body = None
    return status, resp_headers, body
