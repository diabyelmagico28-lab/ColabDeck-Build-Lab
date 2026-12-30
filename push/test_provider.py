import os
import unittest
from unittest.mock import patch
import provider as p


class Provider(unittest.TestCase):
    def setUp(self):
        self.event=p.Event(run="agent_1234567890",state="completed",workspace="a"*32,
                           device="b"*64,event="c"*32)
        self.secret="s"*40
        self.enterContext(patch.dict(os.environ,{"COLABDECK_PUSH_SECRET":self.secret,
            "APNS_ENV":"development","APNS_TOPIC":"example.invalid"}))
        self.enterContext(patch.object(p,"provider_token",return_value="dummy"))
        self.client=self.enterContext(patch.object(p.httpx,"Client")).return_value.__enter__.return_value

    def test_unauthorized(self):
        with self.assertRaises(p.HTTPException):p.push(self.event,"Bearer other")
        self.client.post.assert_not_called()

    def test_delivery(self):
        self.client.post.return_value.status_code=200
        self.assertTrue(p.push(self.event,"Bearer "+self.secret)["sent"])
        args=self.client.post.call_args
        self.assertTrue(args.args[0].startswith("https://api.sandbox.push.apple.com/"))
        self.assertEqual(set(args.kwargs["json"]),{"aps","run","workspace"})
        self.assertEqual(args.kwargs["headers"]["apns-push-type"],"alert")

    def test_apple_reject(self):
        self.client.post.return_value.status_code=410
        with self.assertRaises(p.HTTPException) as exc:p.push(self.event,"Bearer "+self.secret)
        self.assertEqual(exc.exception.status_code,502)
