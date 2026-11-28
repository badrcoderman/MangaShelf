# قرارات البناء ومصدر المكونات

تحديث الدراسة: نُزّلت الخلفية المفتوحة المنشورة تحت حساب Tachimanga وثُبتت مراجعتها خارج هدف التطبيق. تفاصيل الأجزاء القابلة للنقل وعوائق الجسر والتبعيات والبناء في [تقرير بدء النقل](PORTING-AR.md). لم يتغير قرار عدم إدراج ثنائيات العينة في البناء.

## القرار الحالي

واجهة SwiftUI أصلية مخصصة لـ iPhone/iPad، ونواة Swift وC مستقلة. التشابه المطلوب مع Tachimanga هو في تجربة الاستخدام والتنظيم؛ لم ننقل Dart AOT أو مكتبات native من العينة. لا توجد صور أو أصوات أو شعارات من التطبيق في موارد البناء.

هذا اختيار جديد للمشروع، وليس ادعاءً بأن Tachimanga يستخدم SwiftUI. التحليل السابق كشف Flutter وJVM في العينة. يمكن ربط محرك JVM لاحقًا عبر جسر native مستقل، لكن قابلية ذلك على iOS لم تُثبت في هذا البناء.

## الفصل بين المكونات

- `Sources/CSafeArchive`: قارئ حاويات ZIP/EPUB وضغط GZIP وحقول Protobuf محدود الحجم فقط. لا كتابة ملفات ولا تحميل مكتبات ولا تنفيذ bytecode.
- `Sources/ReaderCore`: نماذج المكتبة والمستودعات، حاويات `.cbz`/`.epub`/المجلدات (`LocalContainer`)، النسخ الموحد واستيراد Mihon (`.tachibk`)، إدارة الثقة والتراجع (`StagedExtensionStore`)، عزل الكوكيز (`ExtensionCookieStore`)، خوادم `Komga`/`Kavita`/`Suwayomi` (`RemoteServerSources`)، محرك الترحيل (`SourceMigration`)، نماذج وكاش الترجمة (`TranslationModels`)، ومحوّلات التتبع الخمسة (`TrackingAPI`).
- `iOS/MangaShelf`: واجهة SwiftUI المعتمدة على `DesignTokens` و`StatusBannerCenter`، أنبوب `ImagePipeline`، القارئ المشترك مع شريط المصغّرات ومناطق اللمس، نافذة `SourceWebViewSheet`، طبقة `ReaderTranslation`، وواجهات `RemoteServerViews` و`MigrationView`.
- `runtime-native` و`runtime-host`: جسر `NativeNet` و`NativeChannel` عبر JNI وKotlin وطبقة RxJava 1.x مستقلة (`rx.*`)؛ ربط C/JNI مختبر على المضيف، وتشغيل VM الفعلي على iOS يتطلب بناء Xcode 27 وتجربة iPhone.
- `Tests` و`scripts`: اختبارات Swift في `Tests/ReaderCoreTests` واختبارات C/Python (`test_native.py`, `test_java_bridge_unit.py`, `test_epub_and_tachibk_wire.py`, `test_packaging.py`, `check_ui_resources.py`, `audit_project.py`).

## قواعد مصدر الكود

كل ما يدخل هدف التطبيق الآن هو ملفات نصية جديدة ومكتبات النظام: Foundation وSwiftUI وUIKit وImageIO وUniformTypeIdentifiers وzlib. لم تُدمج تبعية GitHub حتى الآن، لذلك لا توجد أرقام commits مخترعة أو حزم ثنائية مجهولة.

يمنع فحص المشروع وجود IPA/JAR/APK/dylib/framework وأكواد Mach-O/ELF ضمن الملفات الموزعة، باستثناء البيانات الاصطناعية غير التنفيذية المعلنة. هذا فحص منشأ محدود وليس بديلًا عن تدقيق أمني شامل.

الـIPA المعدل خارج مجلد المشروع تمامًا. منه استُخدم وصف بروتوكول الفهرس والآلية العامة كمرجع، دون نسخ بايتات تشغيل أو كود مفكك إلى الهدف.

## مصادر الدراسة التالية

| المصدر | دوره | ما أُنجز من مراجعته |
|---|---|---|
| [Tachimanga الرسمي](https://tachimanga.app/) | متطلبات وتجربة المستخدم | الأدلة الرسمية وسجل التغييرات وصفحة المتجر |
| [Tachimanga/Tachidesk-Server](https://github.com/tachimanga/Tachidesk-Server) | خلفية أصلية منشورة من حساب المشروع | تحديد المستودع ووصفه؛ لم يُبنَ أو يُدمج |
| [Mihon](https://github.com/mihonapp/mihon) | نماذج المصادر والمكتبة والميزات | تحديد البنية العامة؛ لا دمج لكود Android |
| [Tachiyomi](https://github.com/tachiyomiorg) | المرجع التاريخي والتوافق | مرجع تاريخي، لا تثبيت من مرايا مجهولة |
| [SakurasoftLtd/tachiyomi-ios](https://github.com/SakurasoftLtd/tachiyomi-ios) | مرجع UIKit قديم لتقسيم تبويبات iOS | مراجعة commit `ae1016a`؛ نموذج أولي بلا محرك مصادر أو قارئ، ولا يُدمج مباشرة |
| [Suwayomi-Server](https://github.com/Suwayomi/Suwayomi-Server) | مرشح لخلفية توافق الإضافات | تحديد المشروع؛ يلزم اختيار commit وبناء واختبار |
| [Tachidesk-Sorayomi](https://github.com/Suwayomi/Tachidesk-Sorayomi) | مرجع واجهة Flutter | الصفحة الرسمية تصفه مؤرشفًا؛ لم يُعتمد كتَبعية |

مراجعة الصفحات العامة ليست مراجعة لكل سطر. عند اعتماد أي مكوّن لاحقًا يلزم حصر مصدره ورخصته وتبعياته والتغييرات المطبقة عليه، وتثبيت مراجعة محددة واختبارها.

## شرط فتح تشغيل JAR

لا يُضاف زر تثبيت فعّال قبل وجود محرك مبني من مصدر موثوق لـ ARM64 iOS واختبار مسار كامل: فهرس حقيقي، حزمة معروفة، بحث، تفاصيل، فصول وصفحات، ثم اختبار فشل الشبكة وإيقاف التطبيق. يجب أيضًا تحديد سياسة التوقيع والهوية والحدود بين المحرك وملفات المستخدم.

حذف المكتبتين المحقونتين من IPA وحده لا يثبت سلامة بقية ملفاته. لذلك لا نعالج المشكلة بإعادة تغليف العينة.
