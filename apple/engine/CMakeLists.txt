include_directories(${DARKTABLE_BINDIR})

add_library(dtengine SHARED dtengine.c dte_add.c dte_albums.c dte_colorharmonizer.c dte_copy.c dte_curve.c dte_export.c dte_load.c dte_marks.c dte_metadata.c dte_photos.c dte_spektrafilm.c dte_testing.c dte_thumbnail.c dte_trash.c dte_white_balance.c dte_xmp.cc)
set_target_properties(dtengine PROPERTIES
                      LINKER_LANGUAGE CXX
                      LIBRARY_OUTPUT_DIRECTORY ${DARKTABLE_BINDIR}
                      MACOSX_RPATH TRUE
                      INSTALL_RPATH "@loader_path")
target_include_directories(dtengine PRIVATE ${CMAKE_SOURCE_DIR}/src)
target_link_libraries(dtengine PRIVATE lib_darktable ${Exiv2_LIBRARIES})
