"""Offline App Factory backend kit templates. No provider calls during generation."""
from __future__ import annotations

import json
import re
from typing import Any

METHODS = ("get", "post", "put", "patch", "delete", "head", "options")
SEGMENT = re.compile(r"(?:[A-Za-z0-9_~.-]+|\{[A-Za-z_][A-Za-z0-9_]{0,63}\})")
PLATFORMS = {"ios_ipa": ("ios",), "android_apk": ("android",), "flutter": ("flutter",), "both": ("ios", "android")}
BACKEND_OPERATIONS = [
    ("post", "/auth/signup", "signUp"), ("post", "/auth/signin", "signIn"),
    ("post", "/auth/refresh", "refreshSession"), ("get", "/records", "listRecords"),
    ("put", "/records/{id}", "saveRecord"), ("delete", "/records/{id}", "deleteRecord"),
]


def parse_openapi(text: str) -> list[tuple[str, str, str]]:
    """Generate route wrappers from JSON only. Never fetch references or server URLs."""
    if len(text.encode("utf-8")) > 500_000:
        raise ValueError("OpenAPI JSON exceeds 500 KB.")
    try:
        spec = json.loads(text)
    except (ValueError, RecursionError) as exc:
        raise ValueError("Use a valid OpenAPI 3.x JSON export.") from exc
    if not isinstance(spec, dict) or not re.fullmatch(r"3\.[01]\.\d+", str(spec.get("openapi", ""))):
        raise ValueError("OpenAPI 3.0/3.1 JSON is required.")
    paths = spec.get("paths")
    if "$ref" in spec or not isinstance(paths, dict) or len(paths) > 100:
        raise ValueError("External/root references or too many paths are unsupported.")
    operations = []
    for path, value in sorted(paths.items()):
        parts = path.strip("/").split("/") if path != "/" else []
        if (not path.startswith("/") or path.startswith("//") or len(path) > 300
                or (path != "/" and path.endswith("/"))
                or any(p in (".", "..") or not SEGMENT.fullmatch(p) for p in parts)
                or not isinstance(value, dict) or "$ref" in value):
            raise ValueError("Unsupported OpenAPI path; use literal segments and named path parameters.")
        for method in METHODS:
            if method not in value:
                continue
            item = value[method]
            if not isinstance(item, dict) or "$ref" in item:
                raise ValueError("Invalid or referenced operation.")
            # Unique deterministic identifier; original operation IDs are never emitted as code.
            name = re.sub(r"[^A-Za-z0-9_]", "_", str(item.get("operationId", method)))[:48]
            operations.append((method, path, f"op_{len(operations)+1}_{name}"))
            if len(operations) > 60:
                raise ValueError("Limit OpenAPI exports to 60 operations per kit.")
    if not operations:
        raise ValueError("No supported OpenAPI operations.")
    return operations


BACKEND_APP = r"""
from __future__ import annotations

import base64
import json
import logging
import os
import re
from urllib.parse import quote

import httpx
from fastapi import FastAPI, Header, HTTPException
from pydantic import BaseModel, Field

PROVIDER = "__PROVIDER__"
app = FastAPI(title="Backend Kit", version="1.0")
logging.getLogger("httpx").setLevel(logging.WARNING)
logging.getLogger("httpcore").setLevel(logging.WARNING)


class Credentials(BaseModel):
    email: str = Field(min_length=3, max_length=320)
    password: str = Field(min_length=6, max_length=256)


class Refresh(BaseModel):
    refresh_token: str = Field(min_length=1, max_length=8192)


class Record(BaseModel):
    value: str = Field(max_length=4000)


def config():
    if PROVIDER == "firebase":
        project = os.environ.get("FIREBASE_PROJECT_ID", "")
        key = os.environ.get("FIREBASE_WEB_API_KEY", "")
        if not re.fullmatch(r"[a-z][a-z0-9-]{4,29}", project) or not key:
            raise HTTPException(503, "Firebase configuration required")
        return project, key
    project = os.environ.get("SUPABASE_PROJECT_REF", "")
    key = os.environ.get("SUPABASE_PUBLIC_KEY", "")
    # Only the public client key, never a privileged service role.
    if not re.fullmatch(r"[a-z0-9]{6,40}", project) or not key:
        raise HTTPException(503, "Supabase configuration required")
    if not key.startswith("sb_publishable_"):
        try:
            payload = key.split(".")[1]
            role = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))["role"]
            if role != "anon":
                raise ValueError()
        except (ValueError, KeyError, IndexError, TypeError):
            raise HTTPException(503, "Use only a Supabase publishable or anon key") from None
    return project, key


def request(method, url, *, headers=None, auth_request=False, **kw):
    # Every destination is built from fixed provider hosts; no redirect or proxy forwarding.
    try:
        with httpx.Client(timeout=20, follow_redirects=False, trust_env=False) as client:
            response = client.request(method, url, headers=headers, **kw)
            if response.status_code >= 300:
                code = response.status_code
                if code == 429:
                    raise HTTPException(429, "Provider request limit")
                if code in (400, 401, 403, 404, 409):
                    raise HTTPException(401 if auth_request else code, "Provider rejected request")
                raise HTTPException(502, "Provider unavailable")
            return response.json() if response.content else None
    except (httpx.HTTPError, ValueError):
        raise HTTPException(502, "Provider unavailable") from None


def firebase_auth(action, data):
    _, key = config()
    return request("POST", "https://identitytoolkit.googleapis.com/v1/accounts:" + action,
                   params={"key": key}, json=data, auth_request=True)


def supabase_request(method, path, *, token=None, auth_request=False, **kw):
    project, key = config()
    headers = {"apikey": key}
    if token:
        headers["Authorization"] = "Bearer " + token
    extra = kw.pop("extra_headers", {})
    return request(method, f"https://{project}.supabase.co" + path,
                   headers={**headers, **extra}, auth_request=auth_request, **kw)


def session(data):
    if PROVIDER == "firebase":
        return {"access_token": data.get("idToken") or data.get("id_token"),
                "refresh_token": data.get("refreshToken") or data.get("refresh_token"),
                "user_id": data.get("localId") or data.get("user_id"),
                "expires_in": data.get("expiresIn") or data.get("expires_in"),
                "requires_confirmation": False}
    return {"access_token": data.get("access_token"), "refresh_token": data.get("refresh_token"),
            "user_id": (data.get("user") or {}).get("id"), "expires_in": data.get("expires_in"),
            "requires_confirmation": not bool(data.get("access_token"))}


@app.post("/auth/signup")
def sign_up(credentials: Credentials):
    data = credentials.model_dump()
    if PROVIDER == "firebase":
        result = firebase_auth("signUp", {**data, "returnSecureToken": True})
    else:
        result = supabase_request("POST", "/auth/v1/signup", json=data, auth_request=True)
    return session(result)


@app.post("/auth/signin")
def sign_in(credentials: Credentials):
    data = credentials.model_dump()
    if PROVIDER == "firebase":
        result = firebase_auth("signInWithPassword", {**data, "returnSecureToken": True})
    else:
        result = supabase_request("POST", "/auth/v1/token", params={"grant_type": "password"},
                                  json=data, auth_request=True)
    return session(result)


@app.post("/auth/refresh")
def refresh_session(body: Refresh):
    if PROVIDER == "firebase":
        _, key = config()
        result = request("POST", "https://securetoken.googleapis.com/v1/token",
                         params={"key": key}, data={"grant_type": "refresh_token",
                                                   "refresh_token": body.refresh_token}, auth_request=True)
    else:
        result = supabase_request("POST", "/auth/v1/token", params={"grant_type": "refresh_token"},
                                  json=body.model_dump(), auth_request=True)
    return session(result)


def identity(authorization):
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(401, "Bearer access token required")
    token = authorization[7:]
    if not token or len(token) > 8192 or any(c.isspace() for c in token):
        raise HTTPException(401, "Invalid access token")
    if PROVIDER == "firebase":
        users = firebase_auth("lookup", {"idToken": token}).get("users") or []
        uid = users[0].get("localId") if users else None
    else:
        uid = supabase_request("GET", "/auth/v1/user", token=token, auth_request=True).get("id")
    if not isinstance(uid, str) or not re.fullmatch(r"[A-Za-z0-9_-]{1,128}", uid):
        raise HTTPException(401, "Unsupported or invalid user ID")
    return token, uid


def record_id(value):
    if not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", value):
        raise HTTPException(422, "Invalid record ID")
    return value


def firestore_url(uid):
    project, _ = config()
    return (f"https://firestore.googleapis.com/v1/projects/{project}/databases/(default)"
            f"/documents/users/{quote(uid, safe='')}/records")


@app.get("/records")
def list_records(authorization: str | None = Header(None)):
    token, uid = identity(authorization)
    if PROVIDER == "firebase":
        result = request("GET", firestore_url(uid), headers={"Authorization": "Bearer " + token},
                         params={"pageSize": 100})
        records = [{"id": d["name"].rsplit("/", 1)[-1],
                    "value": d.get("fields", {}).get("value", {}).get("stringValue", "")}
                   for d in result.get("documents", [])]
        return {"records": records, "has_more": bool(result.get("nextPageToken"))}
    records = supabase_request("GET", "/rest/v1/backend_kit_records", token=token,
                               params={"owner_id": "eq." + uid, "select": "id,value", "limit": 101})
    return {"records": records[:100], "has_more": len(records) > 100}


@app.put("/records/{id}")
def save_record(id: str, body: Record, authorization: str | None = Header(None)):
    token, uid = identity(authorization)
    uid_record = record_id(id)
    if PROVIDER == "firebase":
        request("PATCH", firestore_url(uid) + "/" + uid_record,
                headers={"Authorization": "Bearer " + token},
                json={"fields": {"value": {"stringValue": body.value}}})
    else:
        supabase_request("POST", "/rest/v1/backend_kit_records", token=token,
                         params={"on_conflict": "owner_id,id"},
                         extra_headers={"Prefer": "resolution=merge-duplicates,return=minimal"},
                         json={"owner_id": uid, "id": uid_record, "value": body.value})
    return {"id": uid_record, "value": body.value}


@app.delete("/records/{id}")
def delete_record(id: str, authorization: str | None = Header(None)):
    token, uid = identity(authorization)
    uid_record = record_id(id)
    if PROVIDER == "firebase":
        request("DELETE", firestore_url(uid) + "/" + uid_record,
                headers={"Authorization": "Bearer " + token})
    else:
        supabase_request("DELETE", "/rest/v1/backend_kit_records", token=token,
                         params={"owner_id": "eq." + uid, "id": "eq." + uid_record})
    return {"deleted": True}
""".lstrip()

FIRESTORE_RULES = """rules_version = '2';
service cloud.firestore {
  match /databases/{database}/documents {
    match /users/{uid}/records/{id} {
      function owner() { return request.auth != null && request.auth.uid == uid; }
      allow read, delete: if owner();
      allow create, update: if owner()
        && request.resource.data.keys().hasOnly(['value'])
        && request.resource.data.value is string
        && request.resource.data.value.size() <= 4000;
    }
  }
}
"""

SUPABASE_SQL = """-- Review and apply manually to a new Supabase project.
create table public.backend_kit_records (
  owner_id uuid not null references auth.users(id) on delete cascade,
  id text not null check (id ~ '^[A-Za-z0-9_-]{1,64}$'),
  value text not null check (char_length(value) <= 4000),
  primary key (owner_id, id)
);
alter table public.backend_kit_records enable row level security;
revoke all on public.backend_kit_records from anon;
grant select, insert, update, delete on public.backend_kit_records to authenticated;
create policy records_read on public.backend_kit_records for select to authenticated using ((select auth.uid()) = owner_id);
create policy records_insert on public.backend_kit_records for insert to authenticated with check ((select auth.uid()) = owner_id);
create policy records_update on public.backend_kit_records for update to authenticated using ((select auth.uid()) = owner_id) with check ((select auth.uid()) = owner_id);
create policy records_delete on public.backend_kit_records for delete to authenticated using ((select auth.uid()) = owner_id);
"""

SWIFT_TRANSPORT = r"""
import Foundation

private final class __CLASS__NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

final class __CLASS__ {
    enum Failure: Error { case invalidURL, invalidParameter, status(Int), tooLarge }
    private let baseURL: URL
    init(baseURL: URL) throws {
        guard baseURL.scheme == "https", baseURL.host != nil, baseURL.user == nil,
              baseURL.password == nil, baseURL.query == nil, baseURL.fragment == nil,
              !baseURL.pathComponents.contains(".."), !baseURL.pathComponents.contains(".") else {
            throw Failure.invalidURL
        }
        self.baseURL = baseURL
    }
    private func send(_ method: String, _ pattern: [String], params: [String: String],
                      query: [String: String], body: Data?, bearer: String?) async throws -> Data {
        var url = baseURL
        for segment in pattern {
            let value: String
            if segment.hasPrefix("{") {
                let key = String(segment.dropFirst().dropLast())
                guard let parameter = params[key], parameter != ".", parameter != "..",
                      parameter.range(of: #"^[A-Za-z0-9._~-]{1,256}$"#, options: .regularExpression) != nil else {
                    throw Failure.invalidParameter
                }
                value = parameter
            } else { value = segment }
            url.appendPathComponent(value)
        }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw Failure.invalidURL }
        if !query.isEmpty {
            components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let finalURL = components.url else { throw Failure.invalidURL }
        var req = URLRequest(url: finalURL, timeoutInterval: 30)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let bearer {
            guard !bearer.isEmpty, !bearer.contains(where: { $0.isWhitespace }) else { throw Failure.invalidParameter }
            req.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization")
        }
        let session = URLSession(configuration: .ephemeral, delegate: __CLASS__NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw Failure.status(code) }
        guard data.count <= 10_000_000 else { throw Failure.tooLarge }
        return data
    }

__METHODS__
}
""".lstrip()

KOTLIN_TRANSPORT = r"""
package com.colabdeck.backendkit

import java.net.URI
import java.net.URLEncoder
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody.Companion.toRequestBody

class __CLASS__(private val baseURL: String) {
    private val client = OkHttpClient.Builder().followRedirects(false).followSslRedirects(false)
        .connectTimeout(30, TimeUnit.SECONDS).readTimeout(30, TimeUnit.SECONDS).build()
    init {
        val uri = URI(baseURL)
        require(uri.scheme == "https" && uri.host != null && uri.userInfo == null &&
            uri.query == null && uri.fragment == null && uri.path.split("/").none { it == "." || it == ".." })
    }
    private fun encode(value: String) = URLEncoder.encode(value, "UTF-8").replace("+", "%20")
    private suspend fun send(method: String, pattern: List<String>, params: Map<String, String>,
                             query: Map<String, String>, body: String?, bearer: String?): String = withContext(Dispatchers.IO) {
        val segments = pattern.map { segment ->
            if (segment.startsWith("{")) {
                val value = requireNotNull(params[segment.drop(1).dropLast(1)])
                require(value != "." && value != ".." && Regex("^[A-Za-z0-9._~-]{1,256}$").matches(value))
                value
            } else segment
        }
        val queryString = query.entries.joinToString("&") { encode(it.key) + "=" + encode(it.value) }
        val target = baseURL.trimEnd('/') + "/" + segments.joinToString("/") +
            (if (queryString.isEmpty()) "" else "?" + queryString)
        require(body == null || method !in listOf("GET", "HEAD"))
        val payload = (body ?: if (method in listOf("POST", "PUT", "PATCH")) "{}" else null)
            ?.toRequestBody("application/json".toMediaType())
        val builder = Request.Builder().url(target).method(method, payload).header("Accept", "application/json")
        if (bearer != null) {
            require(bearer.isNotEmpty() && bearer.none { it.isWhitespace() })
            builder.header("Authorization", "Bearer " + bearer)
        }
        client.newCall(builder.build()).execute().use { response ->
            check(response.isSuccessful) { "HTTP ${response.code}" }
            response.body?.string().orEmpty()
        }
    }

__METHODS__
}
""".lstrip().replace(r"\$", "$")

DART_TRANSPORT = r"""
import 'dart:convert';
import 'dart:io';

class __CLASS__ {
  final Uri baseURL;
  __CLASS__(this.baseURL) {
    if (baseURL.scheme != 'https' || baseURL.host.isEmpty || baseURL.userInfo.isNotEmpty ||
        baseURL.hasQuery || baseURL.hasFragment || baseURL.pathSegments.any((s) => s == '.' || s == '..')) {
      throw ArgumentError('HTTPS base URL required');
    }
  }

  Future<String> _send(String method, List<String> pattern, Map<String, String> params,
      Map<String, String> query, String? body, String? bearer) async {
    final segments = pattern.map((segment) {
      if (!segment.startsWith('{')) return segment;
      final value = params[segment.substring(1, segment.length - 1)];
      if (value == null || value == '.' || value == '..' ||
          !RegExp(r'^[A-Za-z0-9._~-]{1,256}$').hasMatch(value)) {
        throw ArgumentError('Missing or invalid path parameter');
      }
      return value;
    });
    final target = Uri(scheme: 'https', host: baseURL.host, port: baseURL.hasPort ? baseURL.port : null,
      pathSegments: [...baseURL.pathSegments.where((p) => p.isNotEmpty), ...segments],
      queryParameters: query.isEmpty ? null : query);
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 30);
    try {
      final req = await client.openUrl(method, target).timeout(const Duration(seconds: 30));
      req.followRedirects = false;
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (bearer != null) {
        if (bearer.isEmpty || RegExp(r'\s').hasMatch(bearer)) throw ArgumentError('Invalid bearer');
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearer');
      }
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.write(body);
      }
      final response = await req.close().timeout(const Duration(seconds: 30));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException('HTTP ${response.statusCode}');
      }
      return await response.transform(utf8.decoder).join().timeout(const Duration(seconds: 30));
    } finally { client.close(force: true); }
  }

__METHODS__
}
""".lstrip().replace(r"\$", "$")


def rest_client(platform: str, cls: str, operations: list[tuple[str, str, str]]) -> str:
    methods = []
    for method, path, name in operations:
        parts = path.strip("/").split("/") if path != "/" else []
        encoded = json.dumps(parts, ensure_ascii=True)
        verb = method.upper()
        if platform == "ios":
            methods.append(
                f'    func {name}(params: [String: String] = [:], query: [String: String] = [:], '
                f'body: Data? = nil, bearer: String? = nil) async throws -> Data {{\n'
                f'        try await send("{verb}", {encoded}, params: params, query: query, body: body, bearer: bearer)\n    }}')
        elif platform == "android":
            methods.append(
                f'    suspend fun {name}(params: Map<String, String> = emptyMap(), query: Map<String, String> = emptyMap(), '
                f'body: String? = null, bearer: String? = null): String =\n'
                f'        send("{verb}", listOf({", ".join(json.dumps(p) for p in parts)}), params, query, body, bearer)')
        else:
            methods.append(
                f'  Future<String> {name}({{Map<String, String> params = const {{}}, Map<String, String> query = const {{}}, '
                f'String? body, String? bearer}}) =>\n    _send("{verb}", <String>{encoded}, params, query, body, bearer);')
    template = {"ios": SWIFT_TRANSPORT, "android": KOTLIN_TRANSPORT, "flutter": DART_TRANSPORT}[platform]
    return template.replace("__CLASS__", cls).replace("__METHODS__", "\n\n".join(methods))


PUSH_SWIFT = """import UIKit
import UserNotifications
import FirebaseMessaging

@MainActor
enum PushKit {
    // Call on an explicit action; configure Firebase before using this class.
    static func requestPermission() async throws -> Bool {
        let allowed = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])
        if allowed { UIApplication.shared.registerForRemoteNotifications() }
        return allowed
    }

    // Call from UIApplicationDelegate.didRegisterForRemoteNotificationsWithDeviceToken.
    static func registerAPNs(_ deviceToken: Data) {
        Messaging.messaging().apnsToken = deviceToken
    }

    // After APNs registration, send the returned token to YOUR authenticated backend.
    static func registrationToken() async throws -> String {
        try await Messaging.messaging().token()
    }
}
"""

PUSH_KOTLIN = """package com.colabdeck.backendkit

import android.Manifest
import android.app.Activity
import android.os.Build
import com.google.firebase.messaging.FirebaseMessaging
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage

object PushKit {
    fun requestPermission(activity: Activity) {
        if (Build.VERSION.SDK_INT >= 33) {
            activity.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 700)
        }
    }
    fun registrationToken(onToken: (String) -> Unit, onFailure: (Exception?) -> Unit) {
        FirebaseMessaging.getInstance().token.addOnCompleteListener { task ->
            if (task.isSuccessful) task.result?.let(onToken) else onFailure(task.exception)
        }
    }
}

// Register this service in AndroidManifest.xml (see README). Bind refreshed tokens
// to the authenticated user on your server; do not store or log them here.
open class KitMessagingService : FirebaseMessagingService() {
    override fun onNewToken(token: String) {
        super.onNewToken(token)
        // Override in the app to sync this token with its authenticated backend.
    }
    override fun onMessageReceived(message: RemoteMessage) {
        super.onMessageReceived(message)
        // App-specific foreground rendering belongs here.
    }
}
"""

PUSH_DART = """import 'package:firebase_messaging/firebase_messaging.dart';

class PushKit {
  Future<bool> requestPermission() async {
    final settings = await FirebaseMessaging.instance.requestPermission();
    return settings.authorizationStatus == AuthorizationStatus.authorized ||
        settings.authorizationStatus == AuthorizationStatus.provisional;
  }

  Future<String?> registrationToken() => FirebaseMessaging.instance.getToken();
  Stream<String> get refreshedTokens => FirebaseMessaging.instance.onTokenRefresh;
  Stream<RemoteMessage> get foregroundMessages => FirebaseMessaging.onMessage;
}
"""

PUSH_SENDER = """# Explicit manual sender for the project owner. Never expose as a public API.
import argparse
import getpass

def main():
    parser = argparse.ArgumentParser(description="Send one FCM notification using configured ADC")
    parser.add_argument("--send", action="store_true", required=True)
    parser.parse_args()
    import firebase_admin
    from firebase_admin import messaging
    firebase_admin.initialize_app()
    token = getpass.getpass("Authorized device registration token: ").strip()
    title = input("Title: ").strip()
    body = input("Body: ").strip()
    if not token or not title or not body:
        raise SystemExit("Token, title and body are required")
    messaging.send(messaging.Message(token=token, notification=messaging.Notification(title=title, body=body)))
    print("FCM accepted the message.")

if __name__ == "__main__":
    main()
"""

PURCHASE_SWIFT = """import Foundation
import StoreKit

@MainActor
final class PurchaseKit {
    // The app must verify the signed purchase with its server and persist an
    // idempotent entitlement before returning true. Never use a hardcoded true.
    typealias VerifyAndDeliver = (String, String) async throws -> Bool
    private let verifyAndDeliver: VerifyAndDeliver
    private var listener: Task<Void, Never>?

    init(verifyAndDeliver: @escaping VerifyAndDeliver) {
        self.verifyAndDeliver = verifyAndDeliver
    }

    func start() {
        listener?.cancel()
        listener = Task { [weak self] in
            for await result in Transaction.updates {
                guard !Task.isCancelled else { break }
                try? await self?.handle(result)
            }
        }
    }

    func stop() { listener?.cancel(); listener = nil }

    func products(ids: [String]) async throws -> [Product] {
        try await Product.products(for: ids)
    }

    func buy(_ product: Product, accountToken: UUID) async throws {
        guard product.type == .nonConsumable else { return }
        switch try await product.purchase(options: [.appAccountToken(accountToken)]) {
        case .success(let result): try await handle(result)
        case .pending, .userCancelled: return
        @unknown default: return
        }
    }

    func restore() async throws {
        try await AppStore.sync()
        for await result in Transaction.currentEntitlements {
            try await handle(result)
        }
    }

    private func handle(_ result: VerificationResult<Transaction>) async throws {
        guard case .verified(let transaction) = result,
              transaction.productType == .nonConsumable,
              transaction.revocationDate == nil else { return }
        if try await verifyAndDeliver(result.jwsRepresentation, transaction.productID) {
            await transaction.finish()
        }
    }
}
"""

PURCHASE_KOTLIN = """package com.colabdeck.backendkit

import android.app.Activity
import android.content.Context
import com.android.billingclient.api.*

class PurchaseKit(context: Context,
                  private val verifyAndDeliver: (Purchase, (Boolean) -> Unit) -> Unit,
                  private val onError: (Int) -> Unit) {
    private val client = BillingClient.newBuilder(context.applicationContext)
        .enablePendingPurchases(PendingPurchasesParams.newBuilder().enableOneTimeProducts().build())
        .setListener { result, purchases ->
            if (result.responseCode == BillingClient.BillingResponseCode.OK) {
                purchases.orEmpty().forEach(::handle)
            } else if (result.responseCode != BillingClient.BillingResponseCode.USER_CANCELED) {
                onError(result.responseCode)
            }
        }.build()

    fun connect(onReady: () -> Unit) {
        client.startConnection(object : BillingClientStateListener {
            override fun onBillingSetupFinished(result: BillingResult) {
                if (result.responseCode == BillingClient.BillingResponseCode.OK) onReady()
                else onError(result.responseCode)
            }
            override fun onBillingServiceDisconnected() {
                onError(BillingClient.BillingResponseCode.SERVICE_DISCONNECTED)
            }
        })
    }

    fun products(ids: List<String>, onProducts: (List<ProductDetails>) -> Unit) {
        val entries = ids.map { id ->
            QueryProductDetailsParams.Product.newBuilder().setProductId(id)
                .setProductType(BillingClient.ProductType.INAPP).build()
        }
        client.queryProductDetailsAsync(QueryProductDetailsParams.newBuilder().setProductList(entries).build()) { result, details ->
            if (result.responseCode == BillingClient.BillingResponseCode.OK) onProducts(details.productDetailsList)
            else onError(result.responseCode)
        }
    }

    // Use non-consumable one-time products only. Call from the visible Activity.
    fun buy(activity: Activity, product: ProductDetails, accountBinding: String, offerToken: String? = null) {
        require(Regex("^[A-Fa-f0-9]{64}$").matches(accountBinding))
        val details = BillingFlowParams.ProductDetailsParams.newBuilder().setProductDetails(product)
        if (!offerToken.isNullOrBlank()) details.setOfferToken(offerToken)
        val result = client.launchBillingFlow(activity, BillingFlowParams.newBuilder()
            .setProductDetailsParamsList(listOf(details.build())).setObfuscatedAccountId(accountBinding).build())
        if (result.responseCode != BillingClient.BillingResponseCode.OK) onError(result.responseCode)
    }

    fun restore() {
        client.queryPurchasesAsync(QueryPurchasesParams.newBuilder()
            .setProductType(BillingClient.ProductType.INAPP).build()) { result, purchases ->
            if (result.responseCode == BillingClient.BillingResponseCode.OK) purchases.forEach(::handle)
            else onError(result.responseCode)
        }
    }

    private fun handle(purchase: Purchase) {
        if (purchase.purchaseState != Purchase.PurchaseState.PURCHASED) return
        // Verify purchaseToken, product and user on your backend, then persist entitlement.
        // Invoke callback once with true only after successful server verification/delivery.
        verifyAndDeliver(purchase) { delivered ->
            if (delivered && !purchase.isAcknowledged) {
                client.acknowledgePurchase(AcknowledgePurchaseParams.newBuilder()
                    .setPurchaseToken(purchase.purchaseToken).build()) { result ->
                    if (result.responseCode != BillingClient.BillingResponseCode.OK) onError(result.responseCode)
                }
            }
        }
    }

    fun close() = client.endConnection()
}
"""

PURCHASE_DART = """import 'dart:async';
import 'package:in_app_purchase/in_app_purchase.dart';

typedef VerifyAndDeliver = Future<bool> Function(PurchaseDetails purchase);

class PurchaseKit {
  final VerifyAndDeliver verifyAndDeliver;
  final void Function(Object error) onError;
  StreamSubscription<void>? _updates;
  PurchaseKit({required this.verifyAndDeliver, required this.onError});

  void start() {
    if (_updates != null) return;
    _updates = InAppPurchase.instance.purchaseStream.asyncMap((purchases) async {
      for (final purchase in purchases) {
        if (purchase.status == PurchaseStatus.error) {
          onError(purchase.error ?? StateError('Purchase failed'));
        } else if (purchase.status == PurchaseStatus.purchased ||
                   purchase.status == PurchaseStatus.restored) {
          // Verify serverVerificationData and deliver the entitlement idempotently.
          if (await verifyAndDeliver(purchase) && purchase.pendingCompletePurchase) {
            await InAppPurchase.instance.completePurchase(purchase);
          }
        }
      }
    }).listen((_) {}, onError: onError);
  }

  Future<ProductDetailsResponse> products(Set<String> ids) =>
      InAppPurchase.instance.queryProductDetails(ids);

  Future<bool> buy(ProductDetails product, String accountBinding) => InAppPurchase.instance.buyNonConsumable(
      purchaseParam: PurchaseParam(productDetails: product, applicationUserName: accountBinding));

  Future<void> restore() => InAppPurchase.instance.restorePurchases();

  Future<void> dispose() async { await _updates?.cancel(); _updates = null; }
}
"""

PURCHASE_VERIFIER = """
# Server-only helpers. Do not expose directly: caller supplies authenticated
# account binding, allowlisted product and trusted server configuration.
import hashlib
import hmac
import re
import uuid


class VerificationFailed(ValueError):
    pass


def google_account_binding(user_id: str, private_salt: bytes) -> str:
    if not user_id or len(private_salt) < 32:
        raise VerificationFailed("Account binding configuration required")
    return hmac.new(private_salt, user_id.encode("utf-8"), hashlib.sha256).hexdigest()


def _play_get(package_name, product_id, purchase_token):
    import google.auth
    from googleapiclient.discovery import build
    credentials, _ = google.auth.default(scopes=["https://www.googleapis.com/auth/androidpublisher"])
    service = build("androidpublisher", "v3", credentials=credentials, cache_discovery=False)
    return service.purchases().products().get(packageName=package_name, productId=product_id,
                                               token=purchase_token).execute()


def verify_play(purchase_token, product_id, expected_binding, package_name, allowed_products):
    if (product_id not in allowed_products or not purchase_token or len(purchase_token) > 8192
            or not re.fullmatch(r"[A-Fa-f0-9]{64}", expected_binding or "")):
        raise VerificationFailed("Invalid purchase or account binding")
    try:
        data = _play_get(package_name, product_id, purchase_token)
        if (data.get("purchaseState") != 0 or data.get("consumptionState") != 0
                or data.get("quantity", 1) != 1 or data.get("refundableQuantity", 1) != 1
                or data.get("productId", product_id) != product_id
                or not hmac.compare_digest(str(data.get("obfuscatedExternalAccountId", "")), expected_binding)):
            raise VerificationFailed("Purchase rejected")
    except Exception:
        raise VerificationFailed("Purchase could not be verified") from None
    # Use this server-only ID as a UNIQUE constraint in an entitlement transaction.
    return {"provider": "google", "purchase_id": hashlib.sha256(purchase_token.encode()).hexdigest(),
            "product_id": product_id}


def _apple_decode(signed_transaction, root_certificates, environment, bundle_id, app_apple_id):
    from appstoreserverlibrary.models.Environment import Environment
    from appstoreserverlibrary.signed_data_verifier import SignedDataVerifier
    mode = Environment.PRODUCTION if environment == "production" else Environment.SANDBOX
    verifier = SignedDataVerifier(root_certificates, True, mode, bundle_id, app_apple_id)
    return verifier.verify_and_decode_signed_transaction(signed_transaction)


def verify_apple(signed_transaction, product_id, expected_account_token, bundle_id,
                 allowed_products, root_certificates, environment="sandbox", app_apple_id=None):
    if (environment not in ("sandbox", "production") or not root_certificates
            or (environment == "production" and not app_apple_id)
            or product_id not in allowed_products or not signed_transaction or len(signed_transaction) > 65536):
        raise VerificationFailed("Invalid signed purchase or verification configuration")
    try:
        expected = uuid.UUID(str(expected_account_token))
        data = _apple_decode(signed_transaction, root_certificates, environment, bundle_id, app_apple_id)
        if (data.bundleId != bundle_id or data.productId != product_id
                or not data.originalTransactionId or data.revocationDate is not None
                or getattr(data.type, "value", data.type) != "Non-Consumable"
                or uuid.UUID(str(data.appAccountToken)) != expected):
            raise VerificationFailed("Purchase rejected")
    except Exception:
        raise VerificationFailed("Purchase could not be verified") from None
    # This only verifies the supplied signed transaction. Query current App Store
    # status and process revocation/refund notifications before granting access.
    return {"provider": "apple", "purchase_id": str(data.originalTransactionId),
            "product_id": product_id}
"""


README = """# Backend Kit — generated offline

Nothing has been installed, deployed, purchased, uploaded, or provisioned.

## Auth and database
If backend/app.py is included, create and activate a virtual environment, then
install backend/requirements.txt manually. Set the environment variables from
backend/config.example.txt privately and run:
  cd backend
  uvicorn app:app --host 127.0.0.1 --port 8080

Place the server behind a trusted HTTPS reverse proxy before mobile use. Do not
expose an unauthenticated tunnel without request limits and abuse protection.
Enable email/password sign-up and verify provider settings. Supabase email
confirmation may require the user to confirm before a session is returned.
Firebase: activate Cloud Firestore and review/merge firestore.rules (only owner
can access their records). Supabase: create a new table using supabase.sql after
review. Do not overwrite rules or apply SQL automatically to an existing project.
The backend performs Auth REST calls using ONLY a web API/publishable/anon key;
record requests first validate the user's access token. Store tokens securely
on the client, refresh sessions when needed, clear local tokens on logout, and
never store passwords, privileged service keys or purchase tokens in Git.
Record IDs allow letters, digits, hyphens and underscores. Record lists are
limited to 100 entries; has_more indicates further entries exist.

## Mobile API clients
Copy selected source files to the corresponding platform's source tree;
for Android the package is com.colabdeck.backendkit (place under matching Java/Kotlin
directory). For BackendAPI use your own HTTPS server as base URL. Use JSON
encoded credential/body payloads. BackendAPI.signUp/signIn accept JSON with email
and password; refreshSession takes refresh_token. Pass the access_token as
bearer for listRecords, saveRecord and deleteRecord (params: id).
OpenAPIClient methods are listed in operations.json. The supplied OpenAPI server
URLs are ignored: choose a trusted HTTPS base URL yourself. Clients support
ordinary JSON requests, route placeholders, query strings and bearer auth;
they return raw JSON data/string, not schema-generated domain models.
Only common ASCII-safe literal paths and path parameter values are supported.
Referenced schemas are NOT downloaded or interpreted; referenced path items
and operations are rejected. No multipart or streaming is generated.
For Android add OkHttp and kotlinx-coroutines-android compatible with your app.
For iOS use Foundation; for Flutter use dart:io (mobile only).

## Push (if included)
Create/configure Firebase Messaging yourself. iOS: add FirebaseMessaging,
FirebaseCore, enable Push Notifications/APNs configuration and register
the APNs token from the app delegate using PushKit.registerAPNs. Handle token
refresh with MessagingDelegate, and foreground delivery with UNUserNotificationCenterDelegate.
Android: add Firebase Messaging and the Google Services plugin, configure the
project, declare android.permission.POST_NOTIFICATIONS, and register
com.colabdeck.backendkit.KitMessagingService with android:exported="false"
and an intent filter for com.google.firebase.MESSAGING_EVENT. Customize refresh
and foreground handling. Flutter: add firebase_core and firebase_messaging,
initialize Firebase and configure both native platforms manually.
Request OS permission from a deliberate UI action. Configure SDK auto-init
according to consent requirements; do not send device tokens to any third party.
Bind tokens to authenticated users in your own backend and remove associations
on logout. Optional backend/send_push.py sends ONE authorized notification only
when invoked with --send, using private Firebase Admin ADC. Install firebase-admin
separately. Never embed admin credentials in an app.

## Purchases (if included)
Templates support non-consumable one-time purchases only. Configure products
and sandbox test accounts yourself. iOS uses StoreKit 2, Android uses the
Google Play Billing 8+ API (billing dependency), Flutter uses in_app_purchase.
Start purchase listeners at launch, connect BillingClient and restore purchases,
then close listeners/connections at lifecycle end. Pass a real app-specific
server verifier/delivery callback. It MUST validate provider signed transaction
or purchase token, expected package/bundle, product and authenticated account,
reject replay, and persist an entitlement idempotently before returning true.
backend/purchase_verify.py provides server-only Google Play and Apple signed
transaction verification helpers. Install backend/purchase-requirements.txt
manually, configure Google ADC and trusted Apple root certificates and bundle/app
IDs, and use server-issued account bindings (opaque HMAC for Google, UUID for Apple).
Apple signed-payload verification alone is not a current entitlement check: query
current Apple status and process refunds/revocations before delivering. The Flutter
app must confirm its platform-specific account binding is present in the store
response; reject unbound purchases. Persist purchase_id as a UNIQUE entitlement
key in a durable database transaction tied to the authenticated user.
There is deliberately no always-true verifier, no simulated purchase, no
subscription/consumable support, and no auto-created store accounts or billing.
Configure refunds/revocations, account binding and restore reconciliation before
production. Never ship before real sandbox tests and review of SDK requirements.

Documentation:
- https://firebase.google.com/docs/reference/rest/auth
- https://firebase.google.com/docs/firestore/use-rest-api
- https://supabase.com/docs/guides/database/postgres/row-level-security
- https://firebase.google.com/docs/cloud-messaging
- https://developer.apple.com/documentation/storekit
- https://developer.android.com/google/play/billing/integrate
- https://pub.dev/packages/in_app_purchase
"""


def create_kit(platform: str, provider: str, push: bool, purchases: bool,
               openapi_json: str | None) -> dict[str, str]:
    operations = parse_openapi(openapi_json) if openapi_json and openapi_json.strip() else []
    if provider not in ("firebase", "supabase", "none") or platform not in PLATFORMS:
        raise ValueError("Unsupported backend provider or platform.")
    if provider == "none" and not push and not purchases and not operations:
        raise ValueError("Select at least one backend feature.")
    files = {"README.md": README}
    if provider != "none":
        files["backend/app.py"] = BACKEND_APP.replace("__PROVIDER__", provider)
        files["backend/requirements.txt"] = "fastapi>=0.115\nuvicorn>=0.30\nhttpx>=0.27\npydantic>=2.7\n"
        files["backend/config.example.txt"] = (
            "FIREBASE_PROJECT_ID=\nFIREBASE_WEB_API_KEY=\n" if provider == "firebase"
            else "SUPABASE_PROJECT_REF=\nSUPABASE_PUBLIC_KEY=\n")
        if provider == "firebase":
            files["backend/firestore.rules"] = FIRESTORE_RULES
        else:
            files["backend/supabase.sql"] = SUPABASE_SQL
    if operations:
        files["operations.json"] = json.dumps(
            [{"method": method.upper(), "path": path, "client_method": name}
             for method, path, name in operations], indent=2) + "\n"
    if push:
        files["backend/send_push.py"] = PUSH_SENDER
    if purchases:
        files["backend/purchase_verify.py"] = PURCHASE_VERIFIER
        files["backend/purchase-requirements.txt"] = "google-api-python-client>=2\ngoogle-auth>=2\napp-store-server-library>=4\n"
    suffix = {"ios": "swift", "android": "kt", "flutter": "dart"}
    for target in PLATFORMS[platform]:
        def add(name: str, text: str) -> None:
            files[f"{target}/{name}.{suffix[target]}"] = text
        if provider != "none":
            add("BackendAPI", rest_client(target, "BackendAPI", BACKEND_OPERATIONS))
        if operations:
            add("OpenAPIClient", rest_client(target, "OpenAPIClient", operations))
        if push:
            add("PushKit", {"ios": PUSH_SWIFT, "android": PUSH_KOTLIN, "flutter": PUSH_DART}[target])
        if purchases:
            add("PurchaseKit", {"ios": PURCHASE_SWIFT, "android": PURCHASE_KOTLIN, "flutter": PURCHASE_DART}[target])
    return files
