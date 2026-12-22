/*
    color harmonizer's anchor hue (iop/colorharmonizer.c) as darktable
    shows it. the param is a darktable UCS hue, 0 to 1; the module shows and
    applies it as a hue on the RYB (painter's) wheel in degrees: process()
    rounds the RYB hue to whole degrees (get_harmony_nodes, :279-281). the
    conversions are static in the module, so they are restated here with
    the same shared code: _find_max_chroma (:755), _hue_to_srgb (:779),
    _ucs_hue_to_ryb_hue (:858), _build_hue_luts and _ucs_to_ryb_fast
    (:576-611)
*/

#include "dtengine.h"

#include "common/color_ryb.h"
#include "common/colorspaces_inline_conversions.h"

#include <glib.h>
#include <math.h>

#define STEPS 720 // COLORHARMONIZER_RYB_INVERSE_STEPS

static float _ucs_to_ryb_lut[STEPS];

static float _find_max_chroma(const float hue)
{
  const float L_white = Y_to_dt_UCS_L_star(1.0f);
  const float H = hue * DT_2PI_F - M_PI_F;
  const float J = 0.65f;
  float C_lo = 0.f, C_hi = 2.f;
  for(int iter = 0; iter < 16; iter++)
  {
    const float C_mid = (C_lo + C_hi) * 0.5f;
    dt_aligned_pixel_t JCH = { J, C_mid, H, 0.f };
    dt_aligned_pixel_t sRGB;
    dt_UCS_JCH_to_sRGB(JCH, L_white, sRGB);
    if(sRGB[0] >= 0.f && sRGB[1] >= 0.f && sRGB[2] >= 0.f
       && sRGB[0] <= 1.f && sRGB[1] <= 1.f && sRGB[2] <= 1.f)
      C_lo = C_mid;
    else
      C_hi = C_mid;
  }
  return C_lo;
}

static void _hue_to_srgb(const float hue, float rgb[3])
{
  const float L_white = Y_to_dt_UCS_L_star(1.0f);
  const float H = hue * DT_2PI_F - M_PI_F;
  dt_aligned_pixel_t JCH = { 0.65f, _find_max_chroma(hue) * 0.85f, H, 0.f };
  dt_aligned_pixel_t sRGB;
  dt_UCS_JCH_to_sRGB(JCH, L_white, sRGB);
  for(int c = 0; c < 3; c++) rgb[c] = CLAMP(sRGB[c], 0.f, 1.f);
}

static float _ucs_hue_to_ryb_hue(const float ucs_hue)
{
  float rgb[3];
  _hue_to_srgb(ucs_hue, rgb);
  const dt_aligned_pixel_t srgb = { rgb[0], rgb[1], rgb[2], 0.f };
  dt_aligned_pixel_t lrgb;
  dt_sRGB_to_linear_sRGB(srgb, lrgb);
  dt_aligned_pixel_t HCV;
  dt_RGB_2_HCV(lrgb, HCV);
  return dt_rgb_hue_to_ryb_hue(HCV[0]);
}

static gpointer _build_lut(gpointer data)
{
  for(int i = 0; i < STEPS; i++) _ucs_to_ryb_lut[i] = _ucs_hue_to_ryb_hue(i / (float)STEPS);
  return NULL;
}

static void _ensure_lut(void)
{
  static GOnce once = G_ONCE_INIT;
  g_once(&once, _build_lut, NULL);
}

static inline float _hue_lerp(float a, float b, const float t)
{
  if(b - a > 0.5f) b -= 1.0f;
  else if(a - b > 0.5f) a -= 1.0f;
  float r = a + t * (b - a);
  if(r < 0.0f) r += 1.0f;
  return r;
}

float dte_colorharmonizer_ryb_hue(const float ucs)
{
  _ensure_lut();
  const float pos = ucs * STEPS;
  const int i0 = (int)pos % STEPS;
  const int i1 = (i0 + 1) % STEPS;
  return _hue_lerp(_ucs_to_ryb_lut[i0], _ucs_to_ryb_lut[i1], pos - (int)pos);
}

float dte_colorharmonizer_ucs_hue(const float ryb)
{
  _ensure_lut();
  const float target = ryb - floorf(ryb);
  // the table rises around the circle once: find the step that crosses
  // the target, and invert the interpolation within it
  for(int i = 0; i < STEPS; i++)
  {
    const float a = _ucs_to_ryb_lut[i];
    float b = _ucs_to_ryb_lut[(i + 1) % STEPS];
    if(b < a) b += 1.0f; // the step that wraps past 1
    float t = target;
    if(t < a) t += 1.0f;
    if(t >= a && t <= b)
    {
      const float u = (i + (t - a) / (b - a)) / STEPS;
      return u >= 1.0f ? u - 1.0f : u;
    }
  }
  return 0.0f;
}

void dte_colorharmonizer_hue_color(const float ucs, float rgb[3])
{
  _hue_to_srgb(ucs, rgb);
}
