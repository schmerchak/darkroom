import Foundation

/// where the shown image has lost detail at either end: what View > Show
/// Clipping marks on the canvas, in red for highlights and blue for
/// shadows, as Lightroom does. it is judged on the frame the canvas shows,
/// linear Rec.709 with 1.0 at reference white, so it needs no render of
/// its own. it is judged on the codes of an 8-bit sRGB export of the frame:
/// - a highlight is marked where any channel would be 250 or more, at or
///   above 95.597% of white. that is nearly white rather than clipped, as
///   in Lightroom: a tone mapper such as sigmoid approaches white without
///   reaching it, so at 255 a sky that looks blown would hardly be marked
/// - a shadow is crushed where every channel would be 0, at or below
///   1.5e-4 (half a step over the sRGB curve's linear toe), which is
///   darktable's own default for its indicator, -12.69 EV
///   (darktableconfig.xml.in, darkroom/ui/overexposed/lower)
/// any channel for highlights and every channel for shadows is the rule
/// of darktable's indicator in its default mode (overexposed.c:165-177): a
/// saturated color has channels near zero without having lost its shadows.
/// darktable's upper default, 99.99%, is far stricter than the 250 code
public enum DisplayClipping {
  public static let highlight: Float = srgbDecode(250 / 255)
  public static let shadow: Float = srgbDecode(0.5 / 255)

  /// the sRGB transfer function, encoded to linear
  static func srgbDecode(_ v: Float) -> Float {
    v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
  }

  public enum Mark: Equatable, Sendable { case none, highlight, shadow }

  /// a highlight wins over a shadow, as in darktable, which only matters
  /// for a pixel with one channel blown and the others black
  public static func mark(_ r: Float, _ g: Float, _ b: Float) -> Mark {
    if r >= highlight || g >= highlight || b >= highlight { return .highlight }
    if r <= shadow && g <= shadow && b <= shadow { return .shadow }
    return .none
  }

  /// the overlay colors, opaque, in linear sRGB. the blue is lifted toward
  /// cyan: pure blue is too dark to see against crushed shadows
  public static let highlightColor: SIMD4<Float> = [1, 0, 0, 1]
  public static let shadowColor: SIMD4<Float> = [0, 0.25, 1, 1]
}

/// the ends of the range DisplayClipping judges: those marked on the
/// canvas, or those where the photo clips
public struct ClippingEnds: OptionSet, Sendable, Hashable {
  public let rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let highlights = ClippingEnds(rawValue: 1)
  public static let shadows = ClippingEnds(rawValue: 2)
  public static let both: ClippingEnds = [.highlights, .shadows]
}

/// where the sensor itself clipped, from the raw (EditSession.rawClipping()):
/// what View > Show Raw Clipping marks, in magenta, apart from the red and
/// blue of DisplayClipping. it is drawn over them: a photosite at its
/// white point has no detail left for any later module to bring back
public enum RawClipping {
  public static let color: SIMD4<Float> = [1, 0, 1, 1]
}

/// what the canvas's fragment shader is told besides the frame: the
/// layout of `Overlay` in CanvasShader.source
public struct CanvasOverlay: Sendable {
  public var highlightColor = DisplayClipping.highlightColor
  public var shadowColor = DisplayClipping.shadowColor
  public var rawColor = RawClipping.color
  public var highlight = DisplayClipping.highlight
  public var shadow = DisplayClipping.shadow
  /// the ends marked, ClippingEnds' bits; 0 shows the frame as it is
  public var clipping: UInt32 = 0
  private var pad: UInt32 = 0

  public init(clipping: Bool) { self.init(marking: clipping ? .both : []) }
  public init(marking ends: ClippingEnds) { clipping = ends.rawValue }
}

/// the canvas's Metal shaders, here rather than in the app so that tests
/// can run them
public enum CanvasShader {
  public static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct VOut { float4 pos [[position]]; float2 uv; };

    // CanvasOverlay
    struct Overlay {
      float4 highlightColor;
      float4 shadowColor;
      float4 rawColor;
      float highlight;
      float shadow;
      uint clipping;
    };

    // a quad over rect (left, top, right, bottom in clip space), the texture
    // stretched across it
    vertex VOut vmain(uint vid [[vertex_id]], constant float4 &rect [[buffer(0)]]) {
      float2 t = float2(vid & 1, vid >> 1);
      VOut o;
      o.pos = float4(mix(rect.xy, rect.zw, t), 0, 1);
      o.uv = t;
      return o;
    }

    // as vmain, with the texture turned by `turn`, Orientation's bits (1
    // mirrors top to bottom, 2 left to right, 4 swaps x and y): a raw
    // clipping mask made before the image was turned, drawn as it now is.
    // each quad corner samples the point Orientation.unmap() gives
    vertex VOut vframe(uint vid [[vertex_id]], constant float4 &rect [[buffer(0)]],
                       constant uint &turn [[buffer(1)]]) {
      float2 t = float2(vid & 1, vid >> 1);
      VOut o;
      o.pos = float4(mix(rect.xy, rect.zw, t), 0, 1);
      float2 uv = (turn & 4) != 0 ? t.yx : t;
      if ((turn & 2) != 0) uv.x = 1 - uv.x;
      if ((turn & 1) != 0) uv.y = 1 - uv.y;
      o.uv = uv;
      return o;
    }

    // CanvasFrameMap
    struct FrameMap {
      float4 rowX;
      float4 rowY;
      float k;
      uint present;
      uint levels;
    };

    // CanvasImageUniforms
    struct CanvasImage {
      float4 outline;
      float4 backdrop;
      FrameMap frames[2];
      float4 fade;
    };

    static float catmullRom(float x) {
      x = abs(x);
      if (x < 1) return (1.5 * x - 2.5) * x * x + 1;
      if (x < 2) return ((-0.5 * x + 2.5) * x - 4) * x + 2;
      return 0;
    }

    // a frame at texel point t (texel i spans i to i + 1), drawn m.k
    // texels to a canvas pixel: Catmull-Rom, on the mipmap level nearest
    // that size, its kernel widened to a canvas pixel where the level is
    // still finer. sharp at rest, where frames sit off the pixel grid, and
    // where drafts are drawn larger; drawn smaller during a zoom, the
    // mipmaps keep fine detail from flickering. each frame's last texel
    // holds past its edge. with `bounds`, lo and hi are the nearest
    // texels' range, which a sharp filter's ringing overshoots
    static float4 sampleFrame(texture2d<float> tex, float2 t, FrameMap m, bool bounds,
                              thread float4 &lo, thread float4 &hi) {
      float2 size0 = float2(tex.get_width(0), tex.get_height(0));
      float lod = log2(max(m.k, 1e-6));
      uint l = uint(clamp(floor(lod + 0.5), 0.0, float(m.levels - 1)));
      float2 size = float2(tex.get_width(l), tex.get_height(l));
      // the kernel's unit, in texels of the level
      float r = max(1.0, m.k * size.x / size0.x);
      float2 c = t * size / size0 - 0.5;
      int2 last = int2(size) - 1;
      float4 acc = 0;
      if (r > 2) {
        // drawn under half its size before its mipmaps are made
        constexpr sampler lin(filter::linear, address::clamp_to_edge);
        acc = tex.sample(lin, t / size0, level(0));
      } else {
        int2 first = int2(floor(c - 2 * r)) + 1;
        int nx = min(int(floor(c.x + 2 * r)) - first.x + 1, 8), ny = min(int(floor(c.y + 2 * r)) - first.y + 1, 8);
        float wx[8], wy[8];
        float sx = 0, sy = 0;
        for (int i = 0; i < nx; i++) { wx[i] = catmullRom((float(first.x + i) - c.x) / r); sx += wx[i]; }
        for (int j = 0; j < ny; j++) { wy[j] = catmullRom((float(first.y + j) - c.y) / r); sy += wy[j]; }
        for (int j = 0; j < ny; j++) {
          float4 row = 0;
          int y = clamp(first.y + j, 0, last.y);
          for (int i = 0; i < nx; i++) row += wx[i] * tex.read(uint2(clamp(first.x + i, 0, last.x), y), l);
          acc += wy[j] * row;
        }
        acc /= sx * sy;
      }
      if (bounds) {
        int2 near = int2(floor(c));
        float4 a = tex.read(uint2(clamp(near, int2(0), last)), l);
        float4 b = tex.read(uint2(clamp(near + int2(1, 0), int2(0), last)), l);
        float4 d = tex.read(uint2(clamp(near + int2(0, 1), int2(0), last)), l);
        float4 e = tex.read(uint2(clamp(near + int2(1, 1), int2(0), last)), l);
        lo = min(min(a, b), min(d, e));
        hi = max(max(a, b), max(d, e));
      }
      return acc;
    }

    static float2 texel(FrameMap m, float2 p) {
      return float2(dot(m.rowX.xy, p) + m.rowX.z, dot(m.rowY.xy, p) + m.rowY.z);
    }

    // the image: inside its outline the detail frame where it reaches, the
    // whole frame under it elsewhere; a pixel the outline crosses is
    // blended with the backdrop by how much of it the outline covers, so
    // the edges lie where the outline does, between pixels too. then
    // DisplayClipping.mark(), judged on the frame's value without the
    // overshoot of a sharp filter, so that ringing marks nothing
    fragment half4 fimage(VOut in [[stage_in]], texture2d<float> whole [[texture(0)]],
                          texture2d<float> detail [[texture(1)]], constant Overlay &o [[buffer(0)]],
                          constant CanvasImage &im [[buffer(1)]]) {
      float2 p = in.pos.xy;
      float2 cover = clamp(min(p + 0.5, im.outline.zw) - max(p - 0.5, im.outline.xy), 0.0, 1.0);
      float coverage = cover.x * cover.y;
      if (coverage <= 0) return half4(im.backdrop);
      float4 c, lo, hi;
      FrameMap d = im.frames[1], w = im.frames[0];
      float2 td = texel(d, p);
      if (d.present != 0 && all(td >= 0) && all(td <= float2(d.rowX.w, d.rowY.w))) {
        c = sampleFrame(detail, td, d, o.clipping != 0, lo, hi);
        // the photo's preview gives way to its render
        if (im.fade.x < 1 && w.present != 0) {
          float4 l, h;
          c = mix(sampleFrame(whole, texel(w, p), w, false, l, h), c, im.fade.x);
        }
      } else if (w.present != 0) {
        c = sampleFrame(whole, texel(w, p), w, o.clipping != 0, lo, hi);
      } else {
        return half4(im.backdrop);
      }
      if (o.clipping != 0) {
        float3 m = clamp(c.rgb, lo.rgb, hi.rgb);
        if ((o.clipping & 1) != 0 && any(m >= o.highlight)) c = o.highlightColor;
        else if ((o.clipping & 2) != 0 && all(m <= o.shadow)) c = o.shadowColor;
      }
      return half4(mix(im.backdrop, float4(c.rgb, 1), coverage));
    }

    // PickOutline.Style
    struct OutlineStyle { float4 light; float4 dark; float dash; };

    // how much of [0, t] a dash pattern covers, dashes and gaps `d` long
    // starting with a dash
    static float dashed(float t, float d) {
      return floor(t / (2 * d)) * d + min(fmod(t, 2 * d), d);
    }

    // a pick area's outline, blended over the canvas: PickOutline.rings,
    // dark bars then light ones (left, top, right, bottom in device
    // pixels), each pixel shaded by how much of it they cover, so the
    // outline lies where the image's area does, off the pixel grid.
    // PickOutline.shade() is the same on the CPU
    fragment half4 foutline(VOut in [[stage_in]], constant float4 *bars [[buffer(0)]],
                            constant OutlineStyle &s [[buffer(1)]]) {
      float2 p = in.pos.xy;
      float cover[2] = {0, 0};
      for (int i = 0; i < 8; i++) {
        float4 b = bars[i];
        float2 lo = max(p - 0.5, b.xy), hi = min(p + 0.5, b.zw);
        if (any(hi <= lo)) continue;
        float2 o = hi - lo;
        if (s.dash > 0) {
          if (b.z - b.x >= b.w - b.y) o.x = dashed(hi.x - b.x, s.dash) - dashed(lo.x - b.x, s.dash);
          else o.y = dashed(hi.y - b.y, s.dash) - dashed(lo.y - b.y, s.dash);
        }
        cover[i / 4] += o.x * o.y;
      }
      float a = s.dark.a * cover[0] + s.light.a * cover[1];
      if (a <= 0) discard_fragment();
      float3 rgb = (s.dark.rgb * s.dark.a * cover[0] + s.light.rgb * s.light.a * cover[1]) / a;
      return half4(half3(rgb), half(a));
    }

    // CropOverlay.Element
    struct RectStyle { float4 rect; float4 hole; float4 color; };

    // how much of the pixel centered on p the rectangle r (left, top,
    // right, bottom) covers
    static float cover(float4 r, float2 p) {
      float2 o = max(min(p + 0.5, r.zw) - max(p - 0.5, r.xy), 0);
      return o.x * o.y;
    }

    // one piece of crop mode's overlay, blended over the canvas: a
    // rectangle less a hole, each pixel shaded by how much of it is
    // covered. CropOverlay.shade() is the same on the CPU
    fragment half4 frect(VOut in [[stage_in]], constant RectStyle &s [[buffer(0)]]) {
      float a = s.color.a * max(cover(s.rect, in.pos.xy) - cover(s.hole, in.pos.xy), 0.0);
      if (a <= 0) discard_fragment();
      return half4(half3(s.color.rgb), half(a));
    }

    // CropOverlay.Line
    struct LineStyle { float4 ends; float4 color; float width; };

    // a line segment with round ends, blended over the canvas: each pixel
    // shaded by how far its center lies from the segment against half its
    // width. CropOverlay.Line.shade() is the same on the CPU
    fragment half4 fline(VOut in [[stage_in]], constant LineStyle &s [[buffer(0)]]) {
      float2 p = in.pos.xy, a = s.ends.xy, ab = s.ends.zw - s.ends.xy;
      float len2 = dot(ab, ab);
      float t = len2 > 0 ? clamp(dot(p - a, ab) / len2, 0.0, 1.0) : 0.0;
      float d = length(p - (a + t * ab));
      float alpha = s.color.a * clamp(s.width / 2 + 0.5 - d, 0.0, 1.0);
      if (alpha <= 0) discard_fragment();
      return half4(half3(s.color.rgb), half(alpha));
    }

    // a raw clipping mask over the whole image, one byte per image pixel,
    // with mipmaps: where the canvas shows the image smaller than its
    // pixels, a canvas pixel is marked if any pixel under it is
    fragment half4 fraw(VOut in [[stage_in]], texture2d<float> mask [[texture(0)]],
                        constant Overlay &o [[buffer(0)]]) {
      constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge);
      if (mask.sample(s, in.uv).r <= 0) discard_fragment();
      return half4(o.rawColor);
    }
    """
}
