/*
    curves as darktable's curve modules render them, for the frontend to
    draw: tone curve and rgb curve sample their nodes into a table with
    CurveDataSample() (common/curve_tools.c) when committed, and this
    samples them with the same function
*/

#include "dtengine.h"

#include "common/curve_tools.h"

#include <glib.h>
#include <stdlib.h>

int dte_curve_sample(const int type, const int count, const float *x, const float *y,
                     const int resolution, float *values)
{
  if(count < 1 || count > MAX_ANCHORS || resolution < 2 || !x || !y || !values) return 1;
  // the box and output resolution dt_draw_curve_new() and
  // dt_draw_curve_calc_values() set up (gui/draw.h)
  CurveData curve = { .m_spline_type = type, .m_min_x = 0.0f, .m_max_x = 1.0f,
                      .m_min_y = 0.0f, .m_max_y = 1.0f, .m_numAnchors = count };
  for(int k = 0; k < count; k++)
  {
    curve.m_anchors[k].x = x[k];
    curve.m_anchors[k].y = y[k];
  }
  uint16_t *samples = g_new(uint16_t, resolution);
  CurveSample sample = { .m_samplingRes = resolution, .m_outputRes = 0x10000,
                         .m_Samples = samples };
  const int err = CurveDataSample(&curve, &sample);
  if(!err)
    for(int k = 0; k < resolution; k++) values[k] = samples[k] * (1.0f / 0x10000);
  g_free(samples);
  return err ? 1 : 0;
}
