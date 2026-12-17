# MamadGoli Server — نصب سرور VPN با یک دستور

نصب‌کننده سبک به سبک 3x-ui برای سرور لینوکس: با اجرای یک دستور، آخرین نسخه Xray-core روی سرور نصب می‌شود، کاربر اول ساخته می‌شود و لینک آماده `vless://` چاپ می‌شود؛ فقط کپی کنید داخل v2rayNG / Hiddify / NekoBox.

بدون نیاز به دامنه — مناسب **همراه اول و ایرانسل**.

## نصب (یک دستور — روی سرور به‌صورت root)

```bash
bash <(curl -Ls https://raw.githubusercontent.com/Hirad1222/mamadgoli-panel/main/install.sh)
```

همین! بعد از نصب:

- لینک کانفیگ `vless://` مستقیم نمایش داده می‌شود (و اگر `qrencode` نصب باشد QR هم چاپ می‌شود)
- دستور مدیریت `mamadgoli` نصب می‌شود
- سرویس `mamadgoli-xray` اجرا و روی بوت تنظیم می‌شود
- BBR فعال و پورت 443 در فایروال باز می‌شود

## مدیریت بعد از نصب

| دستور | کار |
| --- | --- |
| `mamadgoli add alireza` | ساخت کاربر جدید + نمایش لینک |
| `mamadgoli remove alireza` | حذف کاربر |
| `mamadgoli list` | لیست کاربران |
| `mamadgoli config` | نمایش همه لینک‌ها |
| `mamadgoli menu` | منوی کامل |
| `mamadgoli status` | وضعیت سرویس |
| `mamadgoli update` | آپدیت Xray |
| `mamadgoli uninstall` | حذف کامل |

فایل‌ها در `/etc/mamadgoli/` ذخیره می‌شوند (settings.json و users.tsv).

## چطور لینک دانلود ساخته می‌شود؟

این اسکریپت روی گیت‌هاب هاست شده و لینک خام (raw) آن این است:

```
https://raw.githubusercontent.com/Hirad1222/mamadgoli-panel/main/install.sh
```

- اجرای مستقیم بدون ذخیره فایل: `bash <(curl -Ls URL)` — یعنی curl خروجی را مستقیم به bash می‌دهد
- فقط دانلود: `curl -O https://raw.githubusercontent.com/Hirad1222/mamadgoli-panel/main/install.sh` یا `wget https://...`
- آینه CDN (اگر گیت‌هاب کند بود): `https://cdn.jsdelivr.net/gh/Hirad1222/mamadgoli-panel@main/install.sh`

## مشخصات فنی

- Xray-core آخرین نسخه (دانلود از GitHub Releases، پشتیبانی amd64 / arm64 / armv7)
- پروتکل: VLESS + REALITY (Vision) روی پورت 443
- SNI پیش‌فرض: `www.microsoft.com` (قابل تغییر در `/etc/mamadgoli/settings.json`)
- سرویس systemd با نام `mamadgoli-xray` + Restart=on-failure
- هر کاربر UUID جداگانه در فایل `users.tsv`
- جلوگیری از دسترسی به IP های خصوصی (routing rule)

## نکته برای همراه اول / ایرانسل

کانفیگ REALITY روی شبکه موبایل ایران بدون دامنه و بدون CDN کار می‌کند. اگر سرعت یا پایداری پایین بود:

1. SNI را عوض کنید — در `/etc/mamadgoli/settings.json` مقدار `dest` را مثلاً `www.samsung.com:443` بگذارید و بعد `mamadgoli restart` بزنید (لینک‌ها با `mamadgoli config` دوباره ساخته می‌شوند)
2. مطمئن شوید پورت 443 در Security Group هاست هم باز است
3. اگر IP سرور بلاک شد، IP جدید بگیرید و `mamadgoli menu` بزنید (IP خودکار آپدیت می‌شود)
