#include <metal_stdlib>
using namespace metal;

// ───────────────────────────────────────────────────────────────
//  المرحلة الأخيرة: ملاءمة الصورة + تصحيح الانحراف اللوني الشعاعي + الحدة
// ───────────────────────────────────────────────────────────────
struct FinalParams {
    float2 rectOrigin;   // موضع الصورة داخل الشاشة (بكسل)
    float2 rectSize;     // حجم الصورة داخل الشاشة (بكسل)
    float  kRed;         // معامل تصغير/تكبير القناة الحمراء عند الأطراف
    float  kBlue;        // معامل القناة الزرقاء
    float  falloff;      // كيف يزيد التصحيح من المركز للأطراف
    float  sharpen;      // 0..1
    uint   caEnabled;
    float  pad;
};

kernel void finalPass(texture2d<half, access::sample> src [[texture(0)]],
                      texture2d<half, access::write>  dst [[texture(1)]],
                      constant FinalParams& p          [[buffer(0)]],
                      uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    constexpr sampler s(filter::linear, address::clamp_to_edge);

    float2 pix = float2(gid) + 0.5;
    float2 uv = (pix - p.rectOrigin) / p.rectSize;
    if (uv.x < 0.0 || uv.y < 0.0 || uv.x > 1.0 || uv.y > 1.0) {
        dst.write(half4(0.0h, 0.0h, 0.0h, 1.0h), gid);
        return;
    }

    half4 c = src.sample(s, uv);

    if (p.caEnabled != 0) {
        // مسافة شعاعية مصححة حسب نسبة العرض للارتفاع: 0 في المركز و 1 في الزاوية
        float aspect = p.rectSize.x / p.rectSize.y;
        float2 d = uv - 0.5;
        float r = length(float2(d.x * aspect, d.y)) / length(float2(0.5 * aspect, 0.5));
        float w = pow(saturate(r), p.falloff);
        float2 uvR = 0.5 + d * (1.0 + p.kRed * w);
        float2 uvB = 0.5 + d * (1.0 + p.kBlue * w);
        c.r = src.sample(s, uvR).r;
        c.b = src.sample(s, uvB).b;
    }

    if (p.sharpen > 0.001) {
        float2 texel = 1.0 / float2(src.get_width(), src.get_height());
        half3 n = src.sample(s, uv + float2(texel.x, 0)).rgb
                + src.sample(s, uv - float2(texel.x, 0)).rgb
                + src.sample(s, uv + float2(0, texel.y)).rgb
                + src.sample(s, uv - float2(0, texel.y)).rgb;
        half3 base = src.sample(s, uv).rgb;
        c.rgb += half(p.sharpen) * (base - n * 0.25h);
    }

    dst.write(half4(clamp(c.rgb, 0.0h, 1.0h), 1.0h), gid);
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
