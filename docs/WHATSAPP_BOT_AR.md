# بوت حجز الواتساب — خطوات التشغيل

الكود: `api/whatsapp.js` (الـWebhook) + `api/_wa.js` (المحادثة) + `sql/patch_wa_bot.sql`. مفيش ذكاء اصطناعي ولا تكلفة لكل رسالة (غير تسعير محادثات Meta نفسها).

## الترتيب
1. **Supabase:** شغّل `sql/patch_wa_bot.sql` في SQL Editor. آخر نتيجة هي المفتاح السري → ده `WA_BOT_KEY`.
2. **Meta:** developers.facebook.com → Create App (نوع Business) → أضف منتج WhatsApp. ابدأ بـ**رقم الاختبار** اللي Meta بتديهولك (من غير ما تلمس رقم الصالون) وضيف موبايلك في قايمة المستلمين.
3. من التطبيق هات: **Phone number ID** (WhatsApp → API Setup) و **App Secret** (App settings → Basic).
4. **التوكن الدائم:** business.facebook.com → Business settings → Users → System users → Add (Admin) → Add assets (التطبيق + حساب واتساب، Full control) → Generate token، علّم `whatsapp_business_messaging` و `whatsapp_business_management`، Expiration: Never.
5. **Vercel** → Settings → Environment Variables (علّم Preview عشان staging، وProduction بعدين):
   `WA_VERIFY_TOKEN` (أي كلمة تختارها) · `WA_APP_SECRET` · `WA_TOKEN` · `WA_PHONE_ID` · `WA_BOT_KEY` · `WA_ALLOW` (رقمك مثلاً `01012345678` — البوت يرد عليه بس أثناء التجربة).
   بعد الإضافة اعمل Redeploy لـstaging.
6. **Webhook:** Meta → WhatsApp → Configuration → Callback URL = `https://<رابط-staging>/api/whatsapp` ، Verify token = نفس `WA_VERIFY_TOKEN` ← Verify and save ← اشترك في حقل **messages**.
   لو Vercel Deployment Protection شغّال على الـpreview: Settings → Deployment Protection → Protection Bypass for Automation → انسخ السر وحطه في الرابط: `.../api/whatsapp?x-vercel-protection-bypass=<السر>`.
7. ابعت «عايز أحجز» من موبايلك لرقم الاختبار.

## إيقاف طارئ
`WA_ENABLED=0` في Vercel (+Redeploy) = البوت يسكت تمامًا.

## تغيير الحلاق
دالة النقل المباشر (`public_change_barber`) متقفلة عمدًا في قاعدة البيانات (محتاجة موافقة). فالبوت بيلغي الحجز ويحجز تاني بنفس الخدمات والميعاد مع الحلاق الجديد، والرقم الجديد بيبقى في آخر الطابور (وبيحذّر الزبون قبل ما يكمّل).

## الرقم الحقيقي وذكاء Meta
بوت واحد بس لازم يرد على المحادثة. قبل ما توصل الرقم الحقيقي: عطّل Business AI/الردود التلقائية من إعدادات واتساب بيزنس أو Meta Business Suite، أو استخدم رقم تاني للبوت. اتأكد من ده بتجربة فعلية قبل الإطلاق.
