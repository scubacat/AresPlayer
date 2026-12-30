#include <mpv/client.h>
static inline void stopMedia(mpv_handle *h) {
    const char *args[] = {"stop",NULL};
    mpv_command_async(h,0,args);
}
static inline void writeProperty(mpv_handle *h,const char *name,const char *value) {
    mpv_set_property_async(h,0,name,MPV_FORMAT_STRING,&value);
}
static inline int loadMedia(mpv_handle *h,const char *path,const char *options) {
    const char *args[] = {"loadfile",path,"replace","-1",options,NULL};
    return mpv_command_async(h,0,args);
}
static inline int endError(mpv_event *e) {
    return ((mpv_event_end_file*)e->data)->error;
}
