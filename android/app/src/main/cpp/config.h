/* Minimal LAME build configuration for Android NDK (clang). */
#ifndef LAME_ANDROID_CONFIG_H
#define LAME_ANDROID_CONFIG_H

#define STDC_HEADERS 1
#define HAVE_STDINT_H 1
#define HAVE_INTTYPES_H 1
#define HAVE_ERRNO_H 1
#define HAVE_FCNTL_H 1
#define HAVE_LIMITS_H 1
#define HAVE_STRING_H 1
#define HAVE_UNISTD_H 1
#define HAVE_MEMCPY 1
#define HAVE_STRTOL 1

#define PROTOTYPES 1
#define LAME_LIBRARY_BUILD 1

typedef float ieee754_float32_t;
#define HAVE_IEEE754_FLOAT32_T 1

#endif
