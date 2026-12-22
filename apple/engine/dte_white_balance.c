/*
    white balance as a temperature and a tint, for the frontend's sliders.
    darktable converts in its GTK code, all of it static (iop/temperature.c,
    _temp2mul() and _mul2temp()), so the conversion is restated here: the
    same spectra and the same model of tint, with the inverse solved to
    convergence instead of to one kelvin, so a conversion and its inverse
    give back what they were given
*/

#include "dtengine.h"

#include "common/colorspaces.h"
#include "external/cie_colorimetric_tables.c"

#include <lcms2.h>
#include <math.h>

// temperature.c: DT_IOP_LOWEST_TEMPERATURE and the others
#define _LOWEST_TEMPERATURE 1901.0
#define _HIGHEST_TEMPERATURE 25000.0
#define _LOWEST_TINT 0.135
#define _HIGHEST_TINT 2.326
// below it there is no CIE daylight: a blackbody's spectrum is used
#define _INITIAL_BLACKBODY_TEMPERATURE 4000.0

typedef double (*_spd)(unsigned long int wavelength, double temperature);

// temperature.c _spd_blackbody()
static double _spd_blackbody(unsigned long int wavelength, double temperature)
{
  const long double lambda = (double)wavelength * 1e-9;
#define c1 3.7417715246641281639549488324352159753e-16L
#define c2 0.014387769599838156481252937624049081933L
  return (double)(c1 / (powl(lambda, 5) * (expl(c2 / (lambda * temperature)) - 1.0L)));
#undef c2
#undef c1
}

// temperature.c _spd_daylight()
static double _spd_daylight(unsigned long int wavelength, double temperature)
{
  cmsCIExyY white = { D65xyY.x, D65xyY.y, 1.0 };
  cmsWhitePointFromTemp(&white, temperature);

  const double M = (0.0241 + 0.2562 * white.x - 0.7341 * white.y),
               m1 = (-1.3515 - 1.7703 * white.x + 5.9114 * white.y) / M,
               m2 = (0.0300 - 31.4424 * white.x + 30.0717 * white.y) / M;

  const unsigned long int j
      = ((wavelength - cie_daylight_components[0].wavelength)
         / (cie_daylight_components[1].wavelength - cie_daylight_components[0].wavelength));

  return (cie_daylight_components[j].S[0] + m1 * cie_daylight_components[j].S[1]
          + m2 * cie_daylight_components[j].S[2]);
}

// temperature.c _spectrum_to_XYZ()
static void _spectrum_to_XYZ(double temperature, _spd spd, double XYZ[3])
{
  XYZ[0] = XYZ[1] = XYZ[2] = 0.0;
  for(size_t i = 0; i < cie_1931_std_colorimetric_observer_count; i++)
  {
    const unsigned long int lambda =
      cie_1931_std_colorimetric_observer[0].wavelength
      + (cie_1931_std_colorimetric_observer[1].wavelength
         - cie_1931_std_colorimetric_observer[0].wavelength) * i;
    const double P = spd(lambda, temperature);
    XYZ[0] += P * cie_1931_std_colorimetric_observer[i].xyz.X;
    XYZ[1] += P * cie_1931_std_colorimetric_observer[i].xyz.Y;
    XYZ[2] += P * cie_1931_std_colorimetric_observer[i].xyz.Z;
  }
  const double max = fmax(fmax(XYZ[0], XYZ[1]), XYZ[2]);
  for(int k = 0; k < 3; k++) XYZ[k] /= max;
}

// temperature.c _temperature_to_XYZ()
static void _temperature_to_XYZ(double temperature, double XYZ[3])
{
  temperature = fmin(fmax(temperature, _LOWEST_TEMPERATURE), _HIGHEST_TEMPERATURE);
  _spectrum_to_XYZ(temperature,
                   temperature < _INITIAL_BLACKBODY_TEMPERATURE ? _spd_blackbody : _spd_daylight,
                   XYZ);
}

void dte_wb_coefficients(const double xyz_to_cam[12], double temperature, double tint,
                         double coeffs[4])
{
  // temperature.c _temp2mul(): tint scales the illuminant's Y
  double XYZ[3];
  _temperature_to_XYZ(temperature, XYZ);
  XYZ[1] /= tint;
  // _xyz2mul()
  for(int k = 0; k < 4; k++)
  {
    double cam = 0.0;
    for(int i = 0; i < 3; i++) cam += xyz_to_cam[3 * k + i] * XYZ[i];
    coeffs[k] = 1.0 / cam;
  }
  // _temp_tint_callback(): green is 1
  const double green = coeffs[1];
  for(int k = 0; k < 4; k++) coeffs[k] /= green;
  coeffs[1] = 1.0;
}

// _XYZ_to_temperature(): the temperature in [lo, hi] whose blue to red
// matches, by bisection, here until it stops narrowing rather than to 1 K,
// and the tint that matches green. 0 if both match within darktable's range
static int _solve(const double XYZ[3], double lo, double hi, double *temperature, double *tint)
{
  const double target = XYZ[2] / XYZ[0];
  for(int i = 0; i < 200; i++)
  {
    const double mid = 0.5 * (lo + hi);
    if(mid <= lo || mid >= hi) break;
    double xyz[3];
    _temperature_to_XYZ(mid, xyz);
    if(xyz[2] / xyz[0] > target) hi = mid;
    else lo = mid;
  }
  // of the two ends the bracket closed on, the nearer
  double xlo[3], xhi[3];
  _temperature_to_XYZ(lo, xlo);
  _temperature_to_XYZ(hi, xhi);
  const int high = fabs(xhi[2] / xhi[0] - target) < fabs(xlo[2] / xlo[0] - target);
  const double *const xyz = high ? xhi : xlo;
  const double t = (xyz[1] / xyz[0]) / (XYZ[1] / XYZ[0]);

  *temperature = fmin(fmax(high ? hi : lo, _LOWEST_TEMPERATURE), _HIGHEST_TEMPERATURE);
  *tint = fmin(fmax(t, _LOWEST_TINT), _HIGHEST_TINT);
  const double matched = fabs(xyz[2] / xyz[0] - target) / target;
  return t == *tint && matched < 1e-9 ? 0 : 1;
}

int dte_wb_temperature(const double cam_to_xyz[12], const double coeffs[4],
                       double *temperature, double *tint)
{
  // temperature.c _mul2xyz()
  double XYZ[3] = { 0.0, 0.0, 0.0 };
  for(int k = 0; k < 3; k++)
    for(int i = 0; i < 4; i++)
      XYZ[k] += cam_to_xyz[4 * k + i] * (coeffs[i] > 0.0 ? 1.0 / coeffs[i] : 0.0);

  // over the whole range first, as darktable searches. around 4000 K, where
  // the blackbody gives way to daylight, two temperatures can match; if
  // the one found needs a tint out of range, the other side's may not
  if(!_solve(XYZ, _LOWEST_TEMPERATURE, _HIGHEST_TEMPERATURE, temperature, tint)) return 0;
  double T, t;
  if(!_solve(XYZ, _LOWEST_TEMPERATURE, nextafter(_INITIAL_BLACKBODY_TEMPERATURE, 0.0), &T, &t)
     || !_solve(XYZ, _INITIAL_BLACKBODY_TEMPERATURE, _HIGHEST_TEMPERATURE, &T, &t))
  {
    *temperature = T;
    *tint = t;
    return 0;
  }
  return 1;
}
