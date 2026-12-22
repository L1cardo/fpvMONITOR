add_library(fpvmonitor_recorder STATIC recorder.cpp)
set_target_properties(fpvmonitor_recorder PROPERTIES POSITION_INDEPENDENT_CODE ON)
target_compile_features(fpvmonitor_recorder PUBLIC cxx_std_20)
target_compile_definitions(fpvmonitor_recorder PRIVATE OHOS_PLATFORM)
target_include_directories(fpvmonitor_recorder PUBLIC ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(fpvmonitor_recorder
    PUBLIC fpvmonitor_render
    PRIVATE EGL GLESv3 native_window native_media_venc native_media_codecbase
            native_media_core native_media_avmuxer)
