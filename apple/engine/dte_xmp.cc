/*
    what a sidecar says, read without giving it to the library, for which
    darktable has no function (exif.cc)
*/

#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wshadow"
#include <exiv2/exiv2.hpp>
#pragma GCC diagnostic pop

#include <glib.h>

#include <string>

extern "C" {
#include "dte_library.h"
}

GHashTable *dte_sidecar_fields(const char *path)
{
  GHashTable *fields = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, g_free);
  gchar *text = NULL;
  gsize length = 0;
  if(!g_file_get_contents(path, &text, &length, NULL)) return fields;
  dt_pthread_mutex_lock(&darktable.exiv2_threadsafe);
  try
  {
    Exiv2::XmpData data;
    if(!Exiv2::XmpParser::decode(data, std::string(text, length)))
      for(const auto &field : data)
      {
        const std::string value = field.toString();
        const char *start = value.c_str();
        // as _exif_decode_xmp_data() in exif.cc has it
        while(g_str_has_prefix(start, "lang=") || g_str_has_prefix(start, "charset="))
        {
          while(*start != ' ' && *start) start++;
          while(*start == ' ') start++;
        }
        g_hash_table_insert(fields, g_strdup(field.key().c_str()), g_strdup(start));
      }
  }
  catch(const std::exception &e)
  {
    dt_print(DT_DEBUG_ALWAYS, "[dtengine] could not read %s: %s", path, e.what());
  }
  dt_pthread_mutex_unlock(&darktable.exiv2_threadsafe);
  g_free(text);
  return fields;
}
