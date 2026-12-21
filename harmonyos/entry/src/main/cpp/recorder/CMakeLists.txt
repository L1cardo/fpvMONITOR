add_library(fpvdroid_recorder STATIC recorder.cpp)
set_target_properties(fpvdroid_recorder PROPERTIES POSITION_INDEPENDENT_CODE ON)
target_compile_features(fpvdroid_recorder PUBLIC cxx_std_20)
target_compile_definitions(fpvdroid_recorder PRIVATE OHOS_PLATFORM)
target_include_directories(fpvdroid_recorder PUBLIC ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(fpvdroid_recorder
    PUBLIC fpvdroid_render
    PRIVATE EGL GLESv3 native_window native_media_venc native_media_codecbase
            native_media_core native_media_avmuxer)
