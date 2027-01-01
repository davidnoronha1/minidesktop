#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES3/gl3.h>
#include <gbm.h>

// The types of its functions, which the other three headers have already.
typedef struct gbm_device * (*PFNGBM_CREATE_DEVICEPROC)(int fd);
typedef void (*PFNGBM_BO_DESTROYPROC)(struct gbm_bo *bo);
typedef struct gbm_bo * (*PFNGBM_BO_CREATE_WITH_MODIFIERS2PROC)(struct gbm_device *gbm, uint32_t width, uint32_t height, uint32_t format, const uint64_t *modifiers, const unsigned int count, uint32_t flags);
typedef uint64_t (*PFNGBM_BO_GET_MODIFIERPROC)(struct gbm_bo *bo);
typedef struct gbm_bo * (*PFNGBM_BO_CREATEPROC)(struct gbm_device *gbm, uint32_t width, uint32_t height, uint32_t format, uint32_t flags);
typedef int (*PFNGBM_BO_GET_PLANE_COUNTPROC)(struct gbm_bo *bo);
typedef int (*PFNGBM_BO_GET_FD_FOR_PLANEPROC)(struct gbm_bo *bo, int plane);
typedef uint32_t (*PFNGBM_BO_GET_OFFSETPROC)(struct gbm_bo *bo, int plane);
typedef uint32_t (*PFNGBM_BO_GET_STRIDE_FOR_PLANEPROC)(struct gbm_bo *bo, int plane);
