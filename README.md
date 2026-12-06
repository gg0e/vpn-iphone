# VPN iPhone

تطبيق VPN شخصي للآيفون، مبني بـ Flutter ومحرك [sing-box](https://github.com/SagerNet/sing-box).

## الميزات
- **تلقائي**: يجمع كل السيرفرات المجانية ويختار الأسرع.
- **Cloudflare WARP** مجاني.
- **قوائم مجانية** (VLESS / Hysteria2) من GitHub، وإذا GitHub محظور يستخدم مرايا أو قائمة محفوظة داخل التطبيق.
- **سيرفرك الخاص**: الصق رابط vless:// أو رابط اشتراك.

## تنزيل الـIPA
من صفحة **Releases** بالمستودع، حمّل آخر `VPN.ipa` ووقّعه بشهادتك (الشهادة لازم تدعم Network Extension).

## السيرفر الخاص
شوف `server/install.sh`، ينصب VLESS Reality و Hysteria2 بأمر واحد.

## الترخيص
ملف `PlatformInterface.swift` مقتبس من sing-box-for-apple (GPL-3.0).
