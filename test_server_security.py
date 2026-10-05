import importlib
import io
import os
import unittest
from unittest.mock import patch

os.environ["LOGMEAL_API_KEY"] = "test-only-not-a-real-key"
os.environ["CORS_ORIGINS"] = '["https://app.example.com"]'
import requests
from PIL import Image
from fastapi.testclient import TestClient
import server


class Response:
    def __init__(self, status=200, body=b"{}"):
        self.status_code, self.body = status, body
    def __enter__(self):
        return self
    def __exit__(self, *args):
        pass
    def iter_content(self, chunk_size):
        yield self.body


class SecurityTests(unittest.TestCase):
    def setUp(self):
        self.client = TestClient(server.app)
        image = Image.new("RGB", (8, 8))
        exif = Image.Exif()
        exif[270] = "private metadata"
        buf = io.BytesIO()
        image.save(buf, "JPEG", exif=exif)
        self.image = buf.getvalue()

    def upload(self, content=None):
        return self.client.post("/analyze_image", files={
            "file": ("private-name.jpg", self.image if content is None else content, "image/jpeg")
        })

    def test_no_key_fails_configuration(self):
        with patch.dict(os.environ, {"LOGMEAL_API_KEY": ""}):
            with self.assertRaises(RuntimeError):
                importlib.reload(server)
        importlib.reload(server)

    def test_cors(self):
        for origin, allowed in [("https://app.example.com", True), ("https://evil.example", False)]:
            r = self.client.options("/analyze_image", headers={
                "Origin": origin, "Access-Control-Request-Method": "POST"})
            self.assertEqual(r.status_code, 200 if allowed else 400)
            self.assertEqual("access-control-allow-origin" in r.headers, allowed)
            self.assertNotIn("access-control-allow-credentials", r.headers)

    def test_image_metadata_removed(self):
        with Image.open(io.BytesIO(server.clean_image(self.image))) as image:
            self.assertFalse(image.getexif())
            self.assertNotIn("exif", image.info)

    def test_invalid_and_large_images_never_call_provider(self):
        with patch.object(server.requests, "post") as post:
            self.assertEqual(self.upload(b"not an image").status_code, 422)
            self.assertEqual(self.upload(b"").status_code, 422)
            self.assertEqual(self.upload(b"x" * (server.MAX_IMAGE_BYTES + 1)).status_code, 413)
            self.assertEqual(self.upload(b"x" * (server.MAX_REQUEST_BYTES + 1)).status_code, 413)
            post.assert_not_called()

    def test_provider_failures_do_not_fabricate_food(self):
        for status in [401, 403, 429, 500, 302]:
            with patch.object(server.requests, "post", return_value=Response(status)):
                r = self.upload()
                self.assertEqual(r.status_code, 503)
                self.assertNotIn("food_name", r.json())
        with patch.object(server.requests, "post", side_effect=requests.Timeout):
            self.assertEqual(self.upload().status_code, 504)
        for body in [b"invalid", b"{}", b'{"nutritional_info":null}', b"x" * (server.MAX_RESPONSE_BYTES + 1)]:
            with patch.object(server.requests, "post", return_value=Response(body=body)):
                self.assertEqual(self.upload().status_code, 502)

    def test_valid_analysis_uses_generic_filename(self):
        body = b'{"segmentation_results":[{"recognition_results":[{"name":"Test food"}]}],"nutritional_info":{"calories":100,"carbs":10,"protein":5,"fat":2}}'
        with patch.object(server.requests, "post", return_value=Response(body=body)) as post:
            r = self.upload()
            self.assertEqual(r.status_code, 200)
            self.assertEqual(r.headers["cache-control"], "no-store")
            self.assertEqual(r.json()["meal_calories"], 100)
            self.assertEqual(post.call_args.kwargs["files"]["image"][0], "image.jpg")
            self.assertFalse(post.call_args.kwargs["allow_redirects"])

    def test_prediction_validation_and_model_failure(self):
        data = {"glucose_history":[100], "age":30, "bmi":22, "gender":"F"}
        with patch.object(server, "model_ready", False):
            self.assertEqual(self.client.post("/predict", json=data).status_code, 503)
        for change in [{"glucose_history":[]}, {"glucose_history":[100]*61}, {"age":-1},
                       {"gender":"unknown"}, {"nutrition":{"carbs":-1}}]:
            r = self.client.post("/predict", json={**data, **change})
            self.assertEqual(r.status_code, 422)
            self.assertEqual(r.json(), {"detail":"Invalid request"})
        with patch.object(server, "model_ready", True), patch.object(server, "model", side_effect=RuntimeError("private input")):
            r = self.client.post("/predict", json=data)
            self.assertEqual(r.status_code, 503)
            self.assertNotIn("private input", r.text)


if __name__ == "__main__":
    unittest.main()
