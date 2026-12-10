#include <metal_stdlib>
using namespace metal;

// ───────────────────────────────────────────────────────────────
//  المرحلة الأخيرة: ملاءمة الصورة + تصحيح الانحراف اللوني الجانبي + الحدة
//
//  عدسة النظارة تصغّر الأحمر (يرجع لجوّا) وتكبّر الأزرق (يطلع لبرّا)، والفرق صفر
//  بالمركز ويكبر بسرعة نحو الحواف. نرسل كل لون معكوس هالتشوّه، فيوصل مطابقًا لعينك.
//  التصحيح مربوط بالعدسة (مساحة العين على الشاشة)، مش بحجم الصورة: فيضل صحيحًا
//  مع أي حجم شاشة افتراضية. بوضع 3D (جنبًا إلى جنب) كل عين لها مركز معكوس.
// ───────────────────────────────────────────────────────────────
struct FinalParams {
    float2 rectOrigin;   // موضع الصورة داخل مساحة العين (بكسل)
    float2 rectSize;     // حجم الصورة داخل مساحة العين (بكسل)
    float2 eyeSize;      // مساحة العين: الشاشة كلها، أو نصفها بوضع 3D
    float2 center;       // مركز العدسة: إزاحة كنسبة من نصف العرض/الارتفاع (العين اليسرى؛ تنعكس أفقيًا لليمنى)
    float  kRed;         // إزاحة القناة الحمراء عند الحافة الأفقية للعدسة (نسبة من المسافة للمركز)
    float  kBlue;        // إزاحة القناة الزرقاء
    float  falloff;      // الإزاحة تكبر مثل r^(1+falloff)
    float  sharpen;      // 0..1
    uint   caEnabled;
    uint   sbs;          // 1 = وضع 3D: نفس الصورة لكل عين بتصحيح مستقل
    // ألوان الصورة: نفس ترتيب إعدادات التلفزيونات المعايَرة
    float  exposure;     // مضاعف السطوع بالضوء الخطي
    float  contrast;     // حول الرمادي المتوسط
    float  saturation;   // 1 = كما هي (أوزان Rec.709)
    float  black;        // + يرفع الأسود، − يعمّقه
    float  gammaExp;     // غاما الشاشة المطلوبة ÷ 2.2 (2.4 = BT.1886)
    float  wbR;          // توازن الأبيض (حرارة اللون، D65 = 1,1,1)
    float  wbG;
    float  wbB;
    uint   grade;        // 0 = بدون تعديل
};

// الترتيب: فك الغاما ← توازن الأبيض والسطوع والتشبع بالضوء الخطي ← التباين والأسود ← غاما الشاشة.
static inline half3 gradeColor(half3 c, constant FinalParams& p) {
    float3 v = float3(c);
    float3 lin = pow(max(v, float3(0.0)), float3(2.2));
    lin *= float3(p.wbR, p.wbG, p.wbB) * p.exposure;
    float y = dot(lin, float3(0.2126, 0.7152, 0.0722));
    lin = max(mix(float3(y), lin, float3(p.saturation)), float3(0.0));
    v = pow(lin, float3(1.0 / 2.2));
    v = (v - 0.5) * p.contrast + 0.5;
    v = v + p.black * (1.0 - v);
    v = pow(saturate(v), float3(p.gammaExp));
    return half3(v);
}

static inline bool inside(float2 uv) {
    return all(uv >= 0.0) && all(uv <= 1.0);
}

kernel void finalPass(texture2d<half, access::sample> src [[texture(0)]],
                      texture2d<half, access::write>  dst [[texture(1)]],
                      constant FinalParams& p          [[buffer(0)]],
                      uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    constexpr sampler s(filter::linear, address::clamp_to_edge);

    float2 pix = float2(gid) + 0.5;
    bool rightEye = false;
    if (p.sbs != 0 && pix.x >= p.eyeSize.x) { pix.x -= p.eyeSize.x; rightEye = true; }

    float2 uvG = (pix - p.rectOrigin) / p.rectSize;
    float2 uvR = uvG;
    float2 uvB = uvG;

    if (p.caEnabled != 0) {
        float2 hs = p.eyeSize * 0.5;
        float2 off = float2(rightEye ? -p.center.x : p.center.x, p.center.y);
        float2 c = hs * (1.0 + off);                 // مركز العدسة بالبكسل
        float2 d = pix - c;
        float r = min(length(d) / hs.x, 1.6);         // 1 = الحافة الأفقية للعدسة
        float w = pow(r, p.falloff);
        uvR = (c + d * (1.0 + p.kRed * w) - p.rectOrigin) / p.rectSize;
        uvB = (c + d * (1.0 + p.kBlue * w) - p.rectOrigin) / p.rectSize;
    }

    bool inG = inside(uvG), inR = inside(uvR), inB = inside(uvB);
    if (!inG && !inR && !inB) {
        dst.write(half4(0.0h, 0.0h, 0.0h, 1.0h), gid);
        return;
    }

    // كل لون يُقرأ من مكانه المصحح؛ خارج الصورة = أسود (بدون تمطيط الحواف).
    // إذا الصورة مرقّاة لأكبر من الشاشة (جودة قصوى) نقرأ 4 عينات لكل بكسل ونعدّلها: تنعيم بدون تعرّج.
    float2 px = 1.0 / p.rectSize;                       // بكسل شاشة واحد بإحداثيات الصورة
    bool ss = float(src.get_width()) > p.rectSize.x * 1.3;
    half4 c = half4(0.0h, 0.0h, 0.0h, 1.0h);
    if (ss) {
        const float2 o[4] = { float2(-0.25, -0.25), float2(0.25, -0.25), float2(-0.25, 0.25), float2(0.25, 0.25) };
        for (int i = 0; i < 4; i++) {
            float2 d = o[i] * px;
            if (inG) c.g += src.sample(s, uvG + d).g;
            if (inR) c.r += src.sample(s, uvR + d).r;
            if (inB) c.b += src.sample(s, uvB + d).b;
        }
        c.rgb *= 0.25h;
    } else {
        if (inG) c.g = src.sample(s, uvG).g;
        if (inR) c.r = src.sample(s, uvR).r;
        if (inB) c.b = src.sample(s, uvB).b;
    }

    // حدة ذكية (مثل CAS): تقوّي التفاصيل الناعمة وتخفف عند الحواف القوية حتى ما تطلع هالات
    if (p.sharpen > 0.001 && inG) {
        half3 b  = src.sample(s, uvG).rgb;
        half3 n1 = src.sample(s, uvG + float2(px.x, 0)).rgb;
        half3 n2 = src.sample(s, uvG - float2(px.x, 0)).rgb;
        half3 n3 = src.sample(s, uvG + float2(0, px.y)).rgb;
        half3 n4 = src.sample(s, uvG - float2(0, px.y)).rgb;
        half3 mn = min(b, min(min(n1, n2), min(n3, n4)));
        half3 mx = max(b, max(max(n1, n2), max(n3, n4)));
        half3 amp = sqrt(saturate(min(mn, 1.0h - mx) / max(mx, half3(0.001h))));
        half3 w = amp * (-1.0h / 8.0h);
        half3 res = (b + (n1 + n2 + n3 + n4) * w) / (1.0h + 4.0h * w);
        c.rgb += half(p.sharpen) * (res - b) * 1.5h;
    }

    if (p.grade != 0) c.rgb = gradeColor(clamp(c.rgb, 0.0h, 1.0h), p);
    dst.write(half4(clamp(c.rgb, 0.0h, 1.0h), 1.0h), gid);
}

// ───────────────────────────────────────────────────────────────
//  معالج معايرة الألوان: خطوط خضرا وخطوط حمرا (أو زرقا) مزاحة بمقدار يتحكم فيه اللاعب.
//  لما يركبوا فوق بعض جوّا العدسة، الإزاحة هي بالضبط التصحيح المطلوب بهالنقطة.
//  بوضع 3D العين اليمنى تشوف نفس النمط معكوس (نفس جهة العدسة).
// ───────────────────────────────────────────────────────────────
struct ProbeParams {
    float2 eyeSize;
    float2 point;      // مكان الاختبار (بكسل، العين اليسرى)
    float2 refPoint;   // مرجع بالنص: الألوان متطابقة
    float  offset;     // إزاحة اللون المختبر (بكسل) على المحور
    float  spacing;
    float  halfLen;
    float  sigma;
    uint   axis;       // 0: خطوط عمودية وإزاحة أفقية، 1: خطوط أفقية وإزاحة عمودية
    uint   channel;    // 0 أحمر، 1 أزرق
    uint   sbs;
    uint   pad;
};

static inline float probeLines(float2 pix, float2 ctr, float off, constant ProbeParams& p) {
    float2 q = pix - ctr;
    float along = p.axis == 0 ? q.y : q.x;
    float across = p.axis == 0 ? q.x : q.y;
    if (abs(along) > p.halfLen) return 0.0;
    float sum = 0.0;
    for (int i = -2; i <= 2; i++) {
        float t = across - (float(i) * p.spacing + off);
        sum += exp(-t * t / (2.0 * p.sigma * p.sigma));
    }
    float fade = 1.0 - smoothstep(p.halfLen - 6.0, p.halfLen, abs(along));
    return min(sum, 1.0) * fade;
}

kernel void probePass(texture2d<half, access::write> dst [[texture(0)]],
                      constant ProbeParams& p [[buffer(0)]],
                      uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 pix = float2(gid) + 0.5;
    if (p.sbs != 0 && pix.x >= p.eyeSize.x) { pix.x -= p.eyeSize.x; pix.x = p.eyeSize.x - pix.x; }

    float g = probeLines(pix, p.point, 0.0, p) + probeLines(pix, p.refPoint, 0.0, p);
    float t = probeLines(pix, p.point, p.offset, p) + probeLines(pix, p.refPoint, 0.0, p);
    float ring = abs(length(pix - p.point) - p.halfLen * 1.6);
    float ringI = 0.22 * exp(-ring * ring / 2.0);

    half3 c = half3(ringI);
    c.g += half(min(g, 1.0) * 0.95);
    if (p.channel == 0) c.r += half(min(t, 1.0) * 0.95); else c.b += half(min(t, 1.0) * 0.95);
    dst.write(half4(clamp(c, 0.0h, 1.0h), 1.0h), gid);
}

// ───────────────────────────────────────────────────────────────
//  توليد الفريمات: تقدير الحركة بمطابقة الكتل ثم إنشاء فريم وسطي
// ───────────────────────────────────────────────────────────────
kernel void lumaDown(texture2d<half, access::sample> src [[texture(0)]],
                     texture2d<half, access::write>  dst [[texture(1)]],
                     uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 size = float2(dst.get_width(), dst.get_height());
    float2 o = 0.25 / size;
    float2 uv = (float2(gid) + 0.5) / size;
    half3 c = (src.sample(s, uv + float2(-o.x, -o.y)).rgb + src.sample(s, uv + float2(o.x, -o.y)).rgb
             + src.sample(s, uv + float2(-o.x,  o.y)).rgb + src.sample(s, uv + float2(o.x,  o.y)).rgb) * 0.25h;
    half y = dot(c, half3(0.299h, 0.587h, 0.114h));
    dst.write(half4(y, 0.0h, 0.0h, 1.0h), gid);
}

#define BLK 8
#define RAD 6

kernel void motionSearch(texture2d<half, access::read>   prev  [[texture(0)]],
                         texture2d<half, access::read>   cur   [[texture(1)]],
                         texture2d<float, access::write> mvOut [[texture(2)]],
                         uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= mvOut.get_width() || gid.y >= mvOut.get_height()) return;
    int2 size = int2(cur.get_width(), cur.get_height());
    int2 base = int2(gid) * BLK;

    float best = 1e9;
    int2 bestMv = int2(0);
    for (int dy = -RAD; dy <= RAD; ++dy) {
        for (int dx = -RAD; dx <= RAD; ++dx) {
            float sad = 0.0;
            for (int y = 0; y < BLK; y += 2) {
                for (int x = 0; x < BLK; x += 2) {
                    int2 pc = clamp(base + int2(x, y), int2(0), size - 1);
                    int2 pp = clamp(pc - int2(dx, dy), int2(0), size - 1);
                    sad += abs(float(cur.read(uint2(pc)).r) - float(prev.read(uint2(pp)).r));
                }
            }
            sad += 0.01 * float(abs(dx) + abs(dy));   // تفضيل الحركة الصغيرة
            if (sad < best) { best = sad; bestMv = int2(dx, dy); }
        }
    }
    // 16 عينة لكل كتلة: نخزن متوسط الخطأ لحساب الثقة
    mvOut.write(float4(float2(bestMv), best / 16.0, 0.0), gid);
}

kernel void interpolateFrames(texture2d<half, access::sample>  prev [[texture(0)]],
                              texture2d<half, access::sample>  cur  [[texture(1)]],
                              texture2d<float, access::sample> mv   [[texture(2)]],
                              texture2d<half, access::write>   dst  [[texture(3)]],
                              constant float& lumaScale            [[buffer(0)]],
                              uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 size = float2(dst.get_width(), dst.get_height());
    float2 uv = (float2(gid) + 0.5) / size;

    // شبكة الحركة تغطي الصورة كلها، فنقرأها بنفس الإحداثيات
    float2 gridPx = float2(mv.get_width(), mv.get_height()) * float(BLK) * lumaScale;
    float4 m = mv.sample(s, (uv * size) / gridPx);
    float2 motion = m.xy * lumaScale / size;

    half4 a = prev.sample(s, uv - motion * 0.5);
    half4 b = cur.sample(s, uv + motion * 0.5);
    half4 blended = mix(a, b, 0.5h);

    // ثقة منخفضة (مشهد تغيّر بالكامل) => نعود للفريم الحالي لتجنب التشوهات
    float conf = saturate(1.0 - m.z / 0.10);
    half4 fallback = cur.sample(s, uv);
    dst.write(mix(fallback, blended, half(conf)), gid);
}
