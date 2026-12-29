import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import colab_agent as a


class BackendKitTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.object(a, "WORKSPACE_DIR", self.root))
        (self.root / "demo" / "ios").mkdir(parents=True)
        (self.root / "demo" / "ios" / "project.yml").write_text("name: Demo")
        (self.root / "demo" / "android").mkdir()
        (self.root / "demo" / "pubspec.yaml").write_text("name: demo")

    def make(self, **kw):
        return a.backend_kit_endpoint(a.BackendKitRequest(subdir="demo", **kw))

    def test_firebase_supabase_and_isolation(self):
        for provider in ("firebase", "supabase"):
            result = self.make(platform="both", provider=provider, push=True, purchases=True)
            dest = self.root / result["output_dir"]
            self.assertTrue(dest.is_dir())
            code = (dest / "backend/app.py").read_text(encoding="utf-8")
            compile(code, "generated_backend.py", "exec")
            self.assertIn("def sign_in", code)
            self.assertIn("def save_record", code)
            self.assertTrue((dest / "ios/BackendAPI.swift").is_file())
            self.assertTrue((dest / "android/BackendAPI.kt").is_file())
            self.assertTrue((dest / "ios/PushKit.swift").is_file())
            self.assertTrue((dest / "android/PurchaseKit.kt").is_file())
            rule = "backend/firestore.rules" if provider == "firebase" else "backend/supabase.sql"
            text = (dest / rule).read_text(encoding="utf-8")
            self.assertIn("request.auth.uid" if provider == "firebase" else "auth.uid()", text)
        self.assertEqual((self.root / "demo/ios/project.yml").read_text(), "name: Demo")

    def test_openapi_mobile_wrappers(self):
        document = {"openapi": "3.1.0", "servers": [{"url": "https://untrusted.test"}],
                    "paths": {"/items/{item_id}": {"get": {"operationId": "getItem"},
                                                    "delete": {"operationId": "deleteItem"}}}}
        result = self.make(platform="flutter", provider="none", openapi_json=json.dumps(document))
        dest = self.root / result["output_dir"]
        text = (dest / "flutter/OpenAPIClient.dart").read_text(encoding="utf-8")
        self.assertIn("GET", text)
        self.assertIn("DELETE", text)
        self.assertIn("item_id", text)
        self.assertNotIn("untrusted.test", text)
        self.assertIn("followRedirects = false", text)
        self.assertFalse((dest / "backend/app.py").exists())

    def test_reject_bad_input_and_empty_selection(self):
        for document in ({"openapi": "3.1.0", "paths": {"/../escape": {"get": {}}}},
                         {"openapi": "3.1.0", "paths": {"/x": {"get": {}}}, "$ref": "https://x"}):
            with self.assertRaises(a.HTTPException):
                self.make(platform="both", provider="none", openapi_json=json.dumps(document))
        with self.assertRaises(a.HTTPException):
            self.make(platform="both", provider="none")
        with self.assertRaises(a.HTTPException):
            a.backend_kit_endpoint(a.BackendKitRequest(subdir="../escape", platform="ios_ipa", provider="firebase"))

    def test_auth_and_contract(self):
        route = next(r for r in a.app.routes if r.path == "/api/app/backend-kit")
        self.assertIn(a.verify_token, [d.call for d in route.dependant.dependencies])
        fields = a.app.openapi()["components"]["schemas"]["BackendKitRequest"]["properties"]
        self.assertEqual(set(fields), {"subdir", "platform", "provider", "push", "purchases", "openapi_json"})

    def generated_app(self, provider):
        import types
        module = types.ModuleType("generated_backend_" + provider)
        self.enterContext(patch.dict(sys.modules, {module.__name__: module}))
        code = a.backend_templates.create_kit("ios_ipa", provider, False, False, None)["backend/app.py"]
        exec(compile(code, "generated_backend.py", "exec"), module.__dict__)
        return module

    def test_generated_api_contract_and_auth(self):
        for provider in ("firebase", "supabase"):
            module = self.generated_app(provider)
            api = module.app.openapi()["paths"]
            expected = {(method, path) for method, path, _ in a.backend_templates.BACKEND_OPERATIONS}
            self.assertEqual(expected, {(method, path) for path, ops in api.items() for method in ops})
            with patch.object(module, "request") as request:
                with self.assertRaises(module.HTTPException) as error:
                    module.list_records(None)
                self.assertEqual(error.exception.status_code, 401)
                request.assert_not_called()

    def test_firebase_owner_scoped_calls(self):
        module = self.generated_app("firebase")
        env = {"FIREBASE_PROJECT_ID": "test-project", "FIREBASE_WEB_API_KEY": "test-value"}
        with patch.dict(module.os.environ, env), patch.object(
                module, "request", side_effect=[{"users": [{"localId": "owner1"}]}, {}]) as request:
            result = module.save_record("item1", module.Record(value="hello"), "Bearer user-access")
            self.assertEqual(result["value"], "hello")
            self.assertIn("accounts:lookup", request.call_args_list[0].args[1])
            operation = request.call_args_list[1]
            self.assertIn("/documents/users/owner1/records/item1", operation.args[1])
            self.assertEqual(operation.kwargs["headers"]["Authorization"], "Bearer user-access")

    def test_supabase_owner_and_service_key_rejection(self):
        module = self.generated_app("supabase")
        env = {"SUPABASE_PROJECT_REF": "testproject", "SUPABASE_PUBLIC_KEY": "sb_publishable_test"}
        with patch.dict(module.os.environ, env), patch.object(
                module, "request", side_effect=[{"id": "owner2"}, None]) as request:
            module.save_record("item2", module.Record(value="hello"), "Bearer user-access")
            operation = request.call_args_list[1]
            self.assertEqual(operation.kwargs["json"]["owner_id"], "owner2")
            self.assertEqual(operation.kwargs["params"], {"on_conflict": "owner_id,id"})
            self.assertEqual(operation.kwargs["headers"]["Authorization"], "Bearer user-access")
        with patch.dict(module.os.environ, {**env, "SUPABASE_PUBLIC_KEY": "sb_secret_invalid"}):
            with self.assertRaises(module.HTTPException) as error:
                module.config()
            self.assertEqual(error.exception.status_code, 503)

    def test_openapi_no_provider_connections_and_purchase_safety(self):
        import httpx
        with patch.object(httpx, "Client") as client:
            result = self.make(platform="flutter", provider="firebase", push=True, purchases=True)
            client.assert_not_called()
        dest = self.root / result["output_dir"]
        code = (dest / "flutter/PurchaseKit.dart").read_text(encoding="utf-8")
        self.assertIn("await verifyAndDeliver(purchase) && purchase.pendingCompletePurchase", code)
        self.assertNotIn("verifyAndDeliver(purchase) ||", code)
        self.assertIn("StreamSubscription<void>? _updates", code)
        self.assertTrue((dest / "flutter/BackendAPI.dart").is_file())
        sender = (dest / "backend/send_push.py").read_text(encoding="utf-8")
        compile(sender, "send_push.py", "exec")
        self.assertIn('add_argument("--send", action="store_true", required=True)', sender)

    def test_generated_openapi_wrapper_security_all_platforms(self):
        spec = json.dumps({"openapi": "3.0.3", "paths": {
            "/items/{id}": {"patch": {"operationId": "evil-foo();"}}
        }})
        for platform, file, check in [
            ("ios_ipa", "ios/OpenAPIClient.swift", "completionHandler(nil)"),
            ("android_apk", "android/OpenAPIClient.kt", "followRedirects(false)"),
            ("flutter", "flutter/OpenAPIClient.dart", "followRedirects = false"),
        ]:
            result = self.make(platform=platform, provider="none", openapi_json=spec)
            dest = self.root / result["output_dir"]
            code = (dest / file).read_text(encoding="utf-8")
            self.assertIn("PATCH", code)
            self.assertIn(check, code)
            self.assertNotIn("evil-foo();", code)
            self.assertIn("op_1_evil_foo___", code)

    def test_purchase_verification_helper_fail_closed(self):
        import types
        import uuid
        source = a.backend_templates.create_kit("both", "none", False, True, None)["backend/purchase_verify.py"]
        module = types.ModuleType("generated_verifier")
        exec(compile(source, "purchase_verify.py", "exec"), module.__dict__)
        binding = module.google_account_binding("user", b"x" * 32)
        payload = {"purchaseState": 0, "consumptionState": 0, "productId": "sku",
                   "obfuscatedExternalAccountId": binding, "quantity": 1}
        with patch.object(module, "_play_get", return_value=payload):
            result = module.verify_play("sample-token", "sku", binding, "com.example.app", {"sku"})
            self.assertEqual(result["provider"], "google")
            self.assertNotEqual(result["purchase_id"], "sample-token")
            with self.assertRaises(module.VerificationFailed):
                module.verify_play("sample-token", "sku", "b" * 64, "com.example.app", {"sku"})
        account = uuid.uuid4()
        verified = types.SimpleNamespace(bundleId="com.example.app", productId="sku",
                    originalTransactionId="42", revocationDate=None, type="Non-Consumable",
                    appAccountToken=str(account))
        with patch.object(module, "_apple_decode", return_value=verified):
            result = module.verify_apple("signed-example", "sku", account, "com.example.app",
                                         {"sku"}, [b"mock-certificate"])
            self.assertEqual(result["purchase_id"], "42")
            with self.assertRaises(module.VerificationFailed):
                module.verify_apple("signed-example", "sku", uuid.uuid4(), "com.example.app",
                                    {"sku"}, [b"mock-certificate"])
            verified.revocationDate = 1
            with self.assertRaises(module.VerificationFailed):
                module.verify_apple("signed-example", "sku", account, "com.example.app",
                                    {"sku"}, [b"mock-certificate"])
