# ColabDeck Build Lab

نسخة تجريبية عامة حتى المرحلة الرابعة. اختَر فرع lab-phase-4 لتجربة التطبيق. استخدم مشاريع اختبار فقط، ولا ترفع مفاتيح أو ملفات توقيع أو بيانات شخصية.

[فتح دفتر التجربة في Colab](https://colab.research.google.com/github/diabyelmagico28-lab/ColabDeck-Build-Lab/blob/lab-phase-4/colab/ColabDeck_Launcher.ipynb)

معرّف نسخة iOS التجريبية هو com.colabdeck.buildlab. ملف تحكم المتصفح غير مرفق، ولذلك لا تتوفر وظائفه واختباراته في هذه النسخة.

# 🚀 ColabDeck v3.2 — متجر نماذج الذكاء الاصطناعي المحلية، استوديو 2.5D، ونظام الوكلاء المتعدد على الآيفون

تطبيق iOS أصلي (**SwiftUI** بصيغة `.ipa`، يعتمد على حزمة SwiftPM واحدة فقط هي **GoogleSignIn** `>= 9.0.0`) يحوّل جلسة **Google Colab (GPU)** أو **Kaggle (`T4 × 2` / 30GB VRAM)** أو **RunPod / كمبيوترك المنزلي** إلى خادم ذكاء اصطناعي متكامل تتحكم فيه بالكامل من هاتفك.

يضم الإصدار **`v3.2.0`** جميع الميزات الأساسية وإصلاحات المراجعة الشاملة (**16 مشكلة إضافية فوق `v3.1`** بالإضافة إلى ترقيات V4 للوكلاء والذاكرة والإضافات والكتالوج) لتحسين استقرار توليد الفيديو الحقيقي، I2V، استئناف الوكيل بعد تبديل التبويبات، أمان SSRF، وتوافق SwiftData.

---

## ✨ أبرز المزايا في `v3.2`

- **المتجر (Model Catalog):** تثبيت نماذج LLM و Vision عبر **Ollama** مع اكتشاف النماذج المخصّصة وحجمها الفعلي، منع تكرار مهام التثبيت، كشف أخطاء `pull` الحقيقية من Ollama، نبضات `: ping` أثناء تنزيل نماذج الفيديو عبر SSE، تأكيد الحذف، وتنبيه Offload للنماذج الكبيرة، وشرائط معلومات قابلة للتمرير أفقياً على الشاشات الصغيرة.
- **المحادثة المتقدمة:**
  - نافذة منزلقة (`num_ctx` `4K/8K/16K`) وتدفق SSE مع `: ping` كل 15 ثانية وإلغاء حقيقي للاتصال (`shutdown` + `close`) حتى عند انقطاع العميل فجأة.
  - حفظ محادثات آمن في SwiftData (علاقة عكسية سليمة بدون ازدواج، حارس `!isDeleted`، حقول اختيارية للترحيل السلس من `v2.0` + `ModelContainer` احتياطي في الذاكرة عند التلف).
  - بحث وإعادة تسمية المحادثات، تصدير **Markdown** مخزّن مؤقتاً أثناء البث، نسخ الرد والكود مع عرض اسم اللغة البرمجية، استكمال البث عند تبديل التبويبات، حفظ صور Vision محلياً لإعادة التوليد مع حماية إلغاء الصورة أثناء الضغط، وتحذير عند استخدام صورة مع نموذج نصي فقط.
- **استوديو فيديو 2.5D:**
  - وضع **Parallax 2.5D** غير متزامن مع معالجة اتجاه صور الآيفون (`ImageOps.exif_transpose`) وتفريغ كامل لـ VRAM قبل التحميل، ووضع **نص/صورة ← فيديو (`T2V/I2V`)** مع `WanImageToVideoPipeline` / `LTXImageToVideoPipeline` (`wan22-5b` و`ltx-2.3`)، ومفاتيح كاش مستقلة للوضع النصي مقابل `I2V`.
  - تسطيح تلقائي لمخرجات `diffusers` الخماسية/الرباعية (`_extract_video_frames`)، ترجمة عربية تتجنب نماذج التفكير (`deepseek-r1`) وتنظف كتل `<think>`، تنبيه عند اختيار صورة مع نموذج T2V فقط، مراقبة تغيّر حالة مهام الخلفية مع منع التكرار (`inFlightDownloads`)، وحذف `tempURL` عند فشل التنزيل.
- **الوكيل متعدد المهام والمهارات:**
  - وضع **وكيل واحد** أو **فريق وكلاء (`المخطّط ← المنفّذ ← المراجع`)** مع `max_steps`، استئناف تلقائي فوري للمهمة النشطة بعد تبديل التبويبات أو إعادة الاتصال، منع الكتابة فوق حالة `cancelled`، وحفظ فيديو الوكيل في معرض الاستوديو بدون تكرار أو حذف كملف يتيم.
  - **مستعرض ملفات مساحة العمل** مع تنبيه واضح عند قص الملفات الأكبر من 32KB.
  - **إدارة المهارات (`SKILL`)**: عرض التعليمات، تعديل المهارات المخصّصة في مكانها، التحقق من الحد الأدنى للأحرف (`>= 4` للتعليمات و`>= 2` للهدف)، ومعرّفات حتمية للأسماء العربية، مع نقل ملف المهارات خارج `WORKSPACE_DIR`.
- **الأمان والاستقرار:**
  - حظر نطاق `100.64.0.0/10` (CGNAT) وعناوين IPv4-mapped IPv6 غير العامة عبر `ip.is_global` مع `_SafeRedirectHandler`.
  - تفريغ جميع نماذج Ollama (`/api/ps`) قبل توليد الفيديو أو Parallax أو تنزيل نماذج الفيديو، وتنظيف `active_llm` بتطبيع `:latest`.
  - دعم `http://` تلقائياً لعناوين LAN (`localhost`, `192.168.*`, `10.*`, `172.16-31.*`, `*.local`) عند حذف البروتوكول، وإصلاح `start_server.py` عند تمرير `--host <LAN_IP>`.
  - تصفير مهام الخلفية عند الفصل أو تبديل ملف الخادم، ومنع تلوث `activeModelID` بنماذج الفيديو، وإخفاء زر الفلاش في `QRScannerSheet` للأجهزة بدون فلاش.
  - عزل توكنات ملفات الخوادم في **Keychain**، وربط `sourceURL` في `apps.json` بالإصدار `releases/latest/download/apps.json`.

---

## 🧩 خيارات التشغيل (Multi-Backend)

1. **Google Colab (`colab/ColabDeck_Launcher.ipynb`):** يثبّت المكتبات الناقصة فقط بأمان (`_has_module` بدون `ModuleNotFoundError` لحزمة `google.protobuf`) بما فيها `ftfy`, `sentencepiece`, `protobuf`, `diffusers>=0.32`, و`ffmpeg`.
2. **Kaggle `GPU T4 × 2` (`colab/Kaggle_Launcher.ipynb`):** **30GB VRAM** و**9–12 ساعة للجلسة** مع تجميع VRAM للكارتين و`OLLAMA_SCHED_SPREAD=1`.
3. **كمبيوترك المنزلي أو RunPod / Modal / Vast.ai (`colab/start_server.py`):**
   ```bash
   python3 colab/start_server.py --host 0.0.0.0 --tunnel cloudflared
   ```
   يُعرض عنوان LAN في الـ QR فقط عند استخدام `--host 0.0.0.0`، مع مراقبة حية لحالة النفق والخادم ودعم `--host <LAN_IP>`.

---

## 📲 بناء وتثبيت ملف `ColabDeck.ipa`

1. بناء iOS يحتاج تشغيل مسار Build ColabDeck IPA على macOS. رفع ملفات فرع التجربة وحده لا يشغّل بناء IPA.
2. من قسم **Artifacts** قم بتنزيل **`ColabDeck-iOS-IPA`** وفك الضغط للحصول على **`ColabDeck.ipa`**.
3. عند دفع وسم إصدار مثل `v3.2.0` يتم إنشاء/تحديث Release تلقائياً مع **`ColabDeck.ipa`** و**`apps.json`** (شاملاً `iconURL` و`sha256` و`sourceURL` يشير إلى `latest`). *ملاحظة:* استخدام رابط `apps.json` المباشر داخل AltStore/SideStore يتطلب مستودعاً عاماً أو استضافة عامة للملف؛ في المستودعات الخاصة نزّل الـ IPA من Actions أو Releases.

---

## 🧪 تشغيل الاختبارات محلياً

```bash
python3 colab/build_notebook.py
python3 -m py_compile colab/colab_agent.py colab/build_notebook.py colab/start_server.py
python3 -m unittest discover -s colab/tests -v
```

## أبحاث يوتيوب

فعّل YouTube Data API v3 في مشروعك على Google Cloud وأنشئ مفتاحًا مقيّدًا بالخدمة وتطبيق iOS بمعرّف الحزمة الذي وقّعت به التطبيق. افتح قائمة النموذج داخل المحادثة واختر «أبحاث يوتيوب» أو اضغط رمز الفيديو في مساحة الوكلاء. أدخل المفتاح في الحقل الآمن فقط. حفظه في Keychain اختياري.

- ابحث عن موضوع ضمن آخر ١ أو ٧ أو ٣٠ أو ٩٠ يومًا. رمز البلد يحدد إتاحة نتائج البحث وليس جنسية المشاهدين. وضع الرائج يطلب قائمة mostPopular للبلد.
- للقنوات أدخل @handle أو معرّف UC واحفظه محليًا لو أردت. اسحب لإزالته. التحديث يدوي. تُقرأ حتى ٢٥ نتيجة في الطلب، وتُحسب الوسوم المتكررة عبر فيديوهين مختلفين على الأقل.
- مثال للحساب: ١٢٠٠ مشاهدة خلال ٢٤ ساعة تعني متوسط ٥٠ في الساعة منذ النشر. لو وسيط معدلات عينة القناة ٢٥ فالمضاعف ٢. ليست هذه قراءة مباشرة للساعة الأخيرة. الأعمار وأطوال الفيديوهات المختلفة تؤثر على المقارنة.
- اختر نوع التحليل وأضف الملخص للمسودة. راجع النص الخارجي وعطّل أدوات التنفيذ والملفات عند تحليل بيانات غير موثوقة. الإرسال اليدوي يشارك المسودة مع خادم النموذج المتصل. لا يحصل النموذج على مفتاح البحث.
- لا تشمل النسخة الحالية إحصاءات المالك الخاصة أو التنبيهات التلقائية. للتحقق جرّب مفتاحًا غير صالح، وقناة غير موجودة، ثم بحثًا صالحًا وتأكد من بقاء نص المسودة السابق وعدم إرسالها تلقائيًا.

## App Factory — Screenshot-to-App / Store Kit (Phase 6)

- Select an owned PNG/JPEG screenshot or Figma image export and a vision-capable Gemini model.
  The iOS app sends the image to Google only on explicit analysis; the API key remains in Keychain.
  Review the visual specification, then generate a fresh project. The native/Flutter Design tab
  is a bounded list/grid approximation, not a pixel-perfect reproduction or generated business logic.
- Prepare Arabic and English descriptions and keywords manually or request a Gemini draft.
  Store Kit writes a separate workspace folder with metadata, permission inventory, a draft
  PrivacyInfo.xcprivacy, review notes, and optional resized store screenshots from the supplied image.
  Review SDKs, collected data, required-reason APIs, merged Android permissions, and current store
  requirements before installing the manifest or submitting any listing.
- Artifact inspection shows compressed archive size, expanded entry total and largest entries.
  Optional MobSF static analysis targets a self-hosted instance at 127.0.0.1:8000 on the server.
  Configure COLABDECK_MOBSF_API_KEY as a private environment variable before starting the server;
  do not expose the MobSF instance publicly. No instance is started automatically, and no artifact
  is sent unless MobSF is selected. The UI shows scan status and the returned security score if present.

## App Factory — Backend Kit (Phase 7)

Choose Firebase or Supabase, optional FCM and non-consumable purchases, and/or
import an OpenAPI 3.0/3.1 JSON file. Backend Kit creates a separate draft folder
in the workspace containing source templates and setup instructions, without
overwriting the app, deploying cloud resources, or installing mobile SDKs.
Firebase/Supabase templates include a FastAPI email/password and per-user records
service, access/refresh tokens, Firestore rules or Supabase RLS SQL, and mobile
REST clients. OpenAPI clients generate operation wrappers for JSON requests with
user-selected HTTPS base URLs; server URLs and remote schema references are never
used or fetched. FCM and purchase templates require explicit user configuration,
store accounts, real device tests, and app-specific durable entitlement delivery.
