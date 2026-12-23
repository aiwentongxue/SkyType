"""Generate only the old-iOS target's metadata from the canonical build number."""
import plistlib
from pathlib import Path

root = Path(__file__).resolve().parents[1]
info = plistlib.loads((root / "Config/Info.plist").read_bytes())
info["CFBundleDisplayName"] = "SkyType 兼容版"
info["CFBundleURLTypes"][0]["CFBundleURLSchemes"] = ["skytype-compat-local"]
info.pop("NSBonjourServices", None)
info["NSLocalNetworkUsageDescription"] = "兼容版只连接这台手机上由你启动的 WebDriverAgent，用于测试屏幕和控制手机。"
# iOS 17+ applies ATS to literal IP addresses. No LAN or arbitrary-load exception.
info["NSAppTransportSecurity"] = {
    "NSExceptionDomains": {"127.0.0.1": {"NSExceptionAllowsInsecureHTTPLoads": True}}
}
path = root / ".build/SkyTypeCompat-Info.plist"
path.parent.mkdir(parents=True, exist_ok=True)
payload = plistlib.dumps(info)
if not path.exists() or path.read_bytes() != payload:
    path.write_bytes(payload)
