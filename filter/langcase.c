/*
 * langcase.so - loaded into cupsd with LD_PRELOAD.
 *
 * CUPS 2.4.20 (and Debian's 2.4.2-3+deb12u10 and later, which backport the
 * fix for CVE-2026-61702) validates the "attributes-natural-language" value
 * of every request against a regular expression that only allows lowercase
 * letters, as RFC 8011 section 5.1.9 words it. iOS sends "en-US", so every
 * AirPrint request is answered with client-error-bad-request and the printer
 * cannot be selected on an iPhone.
 *
 * Language tags are case-insensitive (RFC 5646 section 2.1.1). This wrapper
 * makes that one regular expression case-insensitive and leaves every other
 * use of regcomp() alone. The validation itself (allowed characters, length)
 * still runs.
 */

#define _GNU_SOURCE
#include <dlfcn.h>
#include <regex.h>
#include <string.h>

/* Start of the naturalLanguage pattern in cups/ipp.c, ippValidateAttribute(). */
static const char lang_prefix[] = "^((([a-z]{2,3}(-[a-z][a-z][a-z]){0,3})|[a-z]{4,8})";

int regcomp(regex_t *preg, const char *pattern, int cflags)
{
  static int (*real_regcomp)(regex_t *, const char *, int);

  if (!real_regcomp)
    real_regcomp = (int (*)(regex_t *, const char *, int))dlsym(RTLD_NEXT, "regcomp");
  if (!real_regcomp)
    return REG_ESPACE;

  if (pattern && !strncmp(pattern, lang_prefix, sizeof(lang_prefix) - 1))
    cflags |= REG_ICASE;

  return real_regcomp(preg, pattern, cflags);
}
