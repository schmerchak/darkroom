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
  /// 1 marks clipping, 0 shows the frame as it is
  public var clipping: UInt32 = 0
  private var pad: UInt32 = 0

  public init(clipping: Bool) { self.clipping = clipping ? 1 : 0 }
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
      uint present;
    };

    // CanvasImageUniforms
    struct CanvasImage {
      float4 outline;
      float4 backdrop;
      FrameMap frames[2];
    };

    // a frame at texel point t (texel i spans i to i + 1), held at its
    // last texel past its edges
    static float4 sampleFrame(texture2d<float> tex, float2 t) {
      constexpr sampler lin(filter::linear, address::clamp_to_edge);
      return tex.sample(lin, t / float2(tex.get_width(), tex.get_height()));
    }

    static float2 texel(FrameMap m, float2 p) {
      return float2(dot(m.rowX.xy, p) + m.rowX.z, dot(m.rowY.xy, p) + m.rowY.z);
    }

    // the image: inside its outline the detail frame where it reaches, the
    // whole frame under it elsewhere; a pixel the outline crosses is
    // blended with the backdrop by how much of it the outline covers, so
    // the edges lie where the outline does, between pixels too. then
    // DisplayClipping.mark(). the frame is sampled filtered, so at fit a
    // displayed pixel is marked by the blend of the frame pixels under it,
    // which is what it shows
    fragment half4 fimage(VOut in [[stage_in]], texture2d<float> whole [[texture(0)]],
                          texture2d<float> detail [[texture(1)]], constant Overlay &o [[buffer(0)]],
                          constant CanvasImage &im [[buffer(1)]]) {
      float2 p = in.pos.xy;
      float2 cover = clamp(min(p + 0.5, im.outline.zw) - max(p - 0.5, im.outline.xy), 0.0, 1.0);
      float coverage = cover.x * cover.y;
      if (coverage <= 0) return half4(im.backdrop);
      float4 c;
      FrameMap d = im.frames[1], w = im.frames[0];
      float2 td = texel(d, p);
      if (d.present != 0 && all(td >= 0) && all(td <= float2(d.rowX.w, d.rowY.w))) {
        c = sampleFrame(detail, td);
      } else if (w.present != 0) {
        c = sampleFrame(whole, texel(w, p));
      } else {
        return half4(im.backdrop);
      }
      if (o.clipping != 0) {
        if (any(c.rgb >= o.highlight)) c = o.highlightColor;
        else if (all(c.rgb <= o.shadow)) c = o.shadowColor;
      }
      return half4(mix(im.backdrop, float4(c.rgb, 1), coverage));
    }

    // one color, blended over the canvas: PickOutline's bars
    fragment half4 fsolid(VOut in [[stage_in]], constant float4 &color [[buffer(0)]]) {
      return half4(color);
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
