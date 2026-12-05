# نسخة تيليجرام — Telegram Backup

تطبيق أندرويد بياخد ملفات تليفونك ويرفعها على حسابك انت في تيليجرام (Saved Messages):
الصور، الفيديوهات، الصوتيات، وملفات التطبيقات المثبتة (APK).

- بيشتغل بحسابك الشخصي عن طريق TDLib، مش بوت، عشان البوت واقف عند 50 ميجا والحساب العادي بياخد لحد 2 جيجا للملف.
- مش بيدفع أي حاجة: كل الأدوات مجانية (Flutter + TDLib + GitHub Actions للبناء).
- كل ملف بيترفع مرة واحدة بس. التطبيق بيحفظ في قاعدة بيانات محلية اللي اترفع، فالمرة الجديدة بترفع الجديد بس، ولو النت قطع بيكمّل من مكانه.
- الملفات بتتحفظ زي ما هي (document) من غير ضغط، ومقسّمة بالهاشتاج: `#photos` `#videos` `#audio` `#apps`.

## اللي انت لازم تعمله مرة واحدة

1. افتح https://my.telegram.org وسجّل دخول برقمك.
2. API development tools ← اعمل تطبيق جديد (أي اسم، المنصة Android).
3. هات `api_id` و `api_hash` وحطهم في التطبيق أول ما يفتح.

مفيش أي مفتاح أو سر متسجل في الريبو ده.

## البناء

الـ APK بيتبني على GitHub Actions (مجاني للريبو العام) وبينزل على صفحة Releases:

https://github.com/abdoelftaah20045-glitch/telegram-backup/releases/latest

أو من تبويب Actions ← آخر run ← artifact.

## الكود

- `lib/telegram.dart` — تسجيل الدخول ورفع الملفات عن طريق TDLib.
- `lib/backup_engine.dart` — الطابور، إعادة المحاولة، التقدّم.
- `lib/db.dart` — قاعدة البيانات المحلية (sqflite) عشان كل ملف يترفع مرة واحدة.
- `android/app/src/main/kotlin/.../SourcesChannel.kt` — قراءة الصور والفيديوهات والصوتيات من MediaStore، والتطبيقات من PackageManager، وتجميع الـ APK مع الـ splits في ملف واحد.

## التحديثات والتوقيع

كل بناء بيتوقّع بمفتاح واحد ثابت (`android/key.properties` جوه الـ CI من
secrets الريبو: `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`,
`ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`). عشان كده النسخة الجديدة بتتثبّت
فوق القديمة من غير حذف. الـ `versionCode` بيزيد لوحده مع كل run
(`--build-number ${{ github.run_number }}`)، فالنسخة دايمًا بتتقدّم.

**متبقّي (مش مبني لسه):** فحص صفحة الـ release من جوه التطبيق، ولما يلاقي
`versionCode` أحدث ينزّل الـ APK ويسلّمه لـ PackageInstaller عشان ما يحتاجش
ينزّل الملف بإيده.

## سجل الرفع

`lib/record.dart` — تصدير السجل كـ JSON في مجلد Downloads، واستيراده تاني،
وكمان إعادة بناء السجل من الرسائل المحفوظة في تيليجرام نفسه (لو التطبيق
اتحذف، مش بيرفع حاجة مرتين).
