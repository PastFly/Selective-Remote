import json
import unittest
from unittest.mock import patch

import community_update_vm as suite


class CommunityUpdateVaultTests(unittest.TestCase):
    def setUp(self):
        self.cloud = suite.PersonalVaultFixture()
        self.cloud.active = True

    def read(self, path="/v1/vault"):
        return self.cloud.response("GET", path, "Bearer " + self.cloud.token)

    def test_replacement_revision_requires_publication_and_authentication(self):
        with self.assertRaises(RuntimeError):
            self.cloud.publish_replacement_update()
        self.cloud.publish_update()
        self.assertEqual(self.read()[1]["revision"], 2)
        self.assertEqual(self.read("/v1/vault/revisions/3")[0], 404)
        with self.assertRaises(RuntimeError):
            suite.verify_post_install_vault(self.cloud, lambda: False)
        self.assertEqual(self.cloud.current_revision, 2)

        self.cloud.publish_replacement_update()
        self.assertEqual(self.cloud.authenticated_current_reads(), 0)
        self.assertEqual(self.cloud.response("GET", "/v1/vault", None)[0], 401)
        self.assertEqual(self.cloud.authenticated_current_reads(), 0)
        status, envelope = self.read()
        self.assertEqual((status, envelope["revision"]), (200, 3))
        self.assertEqual(self.cloud.authenticated_current_reads(), 1)

    def test_post_install_checks_decrypted_revision_and_profile(self):
        self.cloud.publish_update()
        profile = {"id": self.cloud.record_id, "friendlyName": suite.CLOUD_SENTINEL}
        preferences = {suite.CLOUD_REVISION_KEY: 2}

        def read_preferences():
            return {**preferences, suite.CURRENT_PROFILE_KEY: json.dumps([profile]).encode()}

        def observe(predicate, *_args, **_kwargs):
            self.assertFalse(predicate())
            self.assertEqual(self.read()[1]["revision"], 3)
            preferences[suite.CLOUD_REVISION_KEY] = 3
            self.assertFalse(predicate())
            profile["friendlyName"] = suite.CLOUD_REPLACEMENT_SENTINEL
            self.assertTrue(predicate())

        with patch.object(suite, "preferences", read_preferences), patch.object(suite, "wait_until", observe):
            suite.verify_post_install_vault(self.cloud, lambda: True)


if __name__ == "__main__":
    unittest.main()
