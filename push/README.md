# Optional ColabDeck notifications

Push is off by default. The normal unsigned build and local notifications still work without the provider. The provider is separate from the notebook and must run on a trusted host. One device per live backend is supported. Reconnecting registers it again. The last registration replaces the previous device.

## Provider

Install push/requirements.txt on that host. Configure APNS_TEAM_ID, APNS_KEY_ID, APNS_KEY_PATH (a protected .p8 file outside the repository), APNS_TOPIC (the signed app's bundle identifier), APNS_ENV (development or production) and COLABDECK_PUSH_SECRET (an independent random shared secret of at least 32 characters). Keep the Apple key off Colab and Kaggle. Serve provider:app from this directory with Uvicorn behind HTTPS. Limit the POST /push route to authorized callers. Disable request body, authorization header and device URL logging.

## Notebook

Set COLABDECK_PUSH_RELAY to the full trusted HTTPS URL ending in /push and set COLABDECK_PUSH_SECRET in the notebook runtime before launching. Never paste credentials into the saved notebook. The launcher consumes the secret from the environment, so supply it again before restarting the cell. The backend sends the device token, opaque run, workspace and event identifiers and task state to the relay. No prompt, output or approval arguments are included.

## iPhone

Use a signed app ID and provisioning profile with Push Notifications enabled. For a separately authorized signed target set CODE_SIGN_ENTITLEMENTS to Push.entitlements relative to the ios project and set APNS_ENVIRONMENT to development or production to match the profile and provider. Do not change the unsigned workflow. Enable notifications and the separate APNs switch only for trusted servers. Turn the switch off while connected to remove registration. If an unreachable node still has a registration, reconnect and disable it there or restart that backend.

Test on a physical device with a foreground task, an approval, a locked screen and a terminated app. Verify that tapping opens the original task and that no notification approves an action. Delivery is best effort while the server is alive. There is no persistent push queue or delivery guarantee.
