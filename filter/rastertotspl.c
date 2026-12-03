/*
 * rastertotspl - CUPS raster to TSPL filter for the Nelko PL70e-BT
 * (and other 203 dpi TSPL label printers).
 *
 * Reads CUPS raster (1-bit or 8-bit, K or W/SW colour space) on stdin or
 * from argv[6] and writes one TSPL "BITMAP" job per page to stdout.
 *
 * Options come from the PPD (see ppd/nelko-pl70e-bt.ppd):
 *   Darkness   Default | 0..15      -> DENSITY
 *   PrintSpeed Default | 2..6       -> SPEED
 *   LabelType  Gap2 | Gap3 | Continuous | BlackMark
 *   Halftone   Threshold | Dither
 *   Rotate     Off | On             -> DIRECTION 0 / 1
 *   ShiftX, ShiftY  M3..M0.25, 0, P0.25..P3 (mm; moves the image right / down)
 */

#include <cups/cups.h>
#include <cups/ppd.h>
#include <cups/raster.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define MAX_WIDTH   2048   /* dots */
#define HEAD_WIDTH_MM 108.0 /* print head: 864 dots at 203 dpi */
#define MAX_HEIGHT  24000  /* dots; about 3 m at 203 dpi */

static volatile sig_atomic_t canceled = 0;

static void on_sigterm(int sig)
{
  (void)sig;
  canceled = 1;
}

static const char *choice(ppd_file_t *ppd, const char *keyword, const char *def)
{
  ppd_choice_t *c = ppd ? ppdFindMarkedChoice(ppd, keyword) : NULL;
  return c ? c->choice : def;
}

/* "M1.5" -> -1.5 mm, "P2" -> +2 mm, anything else -> 0; returned in dots. */
static int shift_dots(const char *value, unsigned dpi)
{
  double mm;

  if (!value || (value[0] != 'M' && value[0] != 'P'))
    return 0;
  mm = atof(value + 1);
  if (mm < 0.0 || mm > 20.0)
    return 0;
  if (value[0] == 'M')
    mm = -mm;
  return (int)(mm * (int)dpi / 25.4 + (mm < 0 ? -0.5 : 0.5));
}

int main(int argc, char *argv[])
{
  int fd = 0, page = 0, num_options = 0, status = 0;
  cups_option_t *options = NULL;
  cups_raster_t *ras;
  cups_page_header2_t h;
  ppd_file_t *ppd;
  const char *darkness, *speed, *label, *halftone, *rotate;

  if (argc < 6 || argc > 7) {
    fputs("Usage: rastertotspl job-id user title copies options [file]\n", stderr);
    return 1;
  }
  if (argc == 7 && (fd = open(argv[6], O_RDONLY)) < 0) {
    perror("ERROR: Unable to open raster file");
    return 1;
  }

  signal(SIGTERM, on_sigterm);
  signal(SIGPIPE, SIG_IGN);

  ppd = ppdOpenFile(getenv("PPD"));
  if (ppd) {
    ppdMarkDefaults(ppd);
    num_options = cupsParseOptions(argv[5], 0, &options);
    cupsMarkOptions(ppd, num_options, options);
  } else {
    fputs("DEBUG: rastertotspl: no PPD, using built-in defaults\n", stderr);
  }

  darkness = choice(ppd, "Darkness", "8");
  speed    = choice(ppd, "PrintSpeed", "4");
  label    = choice(ppd, "LabelType", "Gap3");
  halftone = choice(ppd, "Halftone", "Threshold");
  rotate   = choice(ppd, "Rotate", "Off");

  if (!(ras = cupsRasterOpen(fd, CUPS_RASTER_READ))) {
    fputs("ERROR: Unable to read raster data\n", stderr);
    return 1;
  }

  while (!canceled && cupsRasterReadHeader2(ras, &h)) {
    unsigned width = h.cupsWidth, height = h.cupsHeight;
    unsigned inbytes = (width + 7) / 8, wbytes, outwidth, x, y;
    unsigned dpi_x = h.HWResolution[0] ? h.HWResolution[0] : 203;
    unsigned dpi_y = h.HWResolution[1] ? h.HWResolution[1] : 203;
    int xoff;
    int dx = shift_dots(choice(ppd, "ShiftX", "0"), dpi_x);
    int dy = shift_dots(choice(ppd, "ShiftY", "0"), dpi_y);
    int ink_is_set = h.cupsColorSpace == CUPS_CSPACE_K; /* else W/SW: 0 = black */
    int dither = !strcmp(halftone, "Dither") && h.cupsBitsPerPixel == 8;
    unsigned copies = h.NumCopies ? h.NumCopies : 1;

    /*
     * The printer centres the SIZE width on its print head, but only in
     * whole-byte (1 mm) steps, so a print area as wide as the label lands up
     * to 1 mm off and cannot be nudged precisely. Instead every page is sent
     * as a bitmap the full width of the head, which the printer has nothing
     * to centre, and the label image is placed inside it: centred, then moved
     * by ShiftX. Parts pushed past either end of the head are cropped.
     */
    outwidth = (unsigned)(HEAD_WIDTH_MM * dpi_x / 25.4 / 8.0 + 0.5) * 8;
    if (outwidth < width)
      outwidth = (width + 7) / 8 * 8;
    xoff = ((int)outwidth - (int)width) / 2 + dx;
    wbytes = (outwidth + 7) / 8;
    unsigned char *line, *out;
    int *err_cur = NULL, *err_next = NULL;

    page++;

    if ((h.cupsBitsPerPixel != 1 && h.cupsBitsPerPixel != 8) ||
        h.cupsNumColors != 1 || width == 0 || height == 0 ||
        width > MAX_WIDTH || height > MAX_HEIGHT || h.cupsBytesPerLine == 0 ||
        h.cupsBytesPerLine < (h.cupsBitsPerPixel == 8 ? width : inbytes)) {
      fprintf(stderr, "ERROR: Unsupported raster page (%ux%u, %u bpp, %u colours)\n",
              width, height, h.cupsBitsPerPixel, h.cupsNumColors);
      status = 1;
      break;
    }

    fprintf(stderr, "DEBUG: rastertotspl: page %d %ux%u dots, %u bpp, cspace %d, shift %d,%d\n",
            page, width, height, h.cupsBitsPerPixel, (int)h.cupsColorSpace, dx, dy);

    line = malloc(h.cupsBytesPerLine);
    out = malloc((size_t)wbytes * height);
    if (dither) {
      err_cur = calloc(width + 2, sizeof(int));
      err_next = calloc(width + 2, sizeof(int));
    }
    if (!line || !out || (dither && (!err_cur || !err_next))) {
      fputs("ERROR: Out of memory\n", stderr);
      return 1;
    }
    memset(out, 0xff, (size_t)wbytes * height); /* TSPL: 1 = white, 0 = black */

    for (y = 0; y < height && !canceled; y++) {
      int ty = (int)y + dy;

      if (cupsRasterReadPixels(ras, line, h.cupsBytesPerLine) != h.cupsBytesPerLine) {
        fputs("ERROR: Short read on raster data\n", stderr);
        status = 1;
        break;
      }
      if (dither) {
        int *t = err_cur;
        err_cur = err_next;
        err_next = t;
        memset(err_next, 0, (width + 2) * sizeof(int));
      }

      for (x = 0; x < width; x++) {
        int black, tx;

        if (h.cupsBitsPerPixel == 1) {
          int bit = (line[x >> 3] & (0x80 >> (x & 7))) != 0;
          black = ink_is_set ? bit : !bit;
        } else {
          int lum = ink_is_set ? 255 - line[x] : line[x];
          if (dither) { /* Floyd-Steinberg */
            int v = lum + err_cur[x + 1] / 16, e;
            black = v < 128;
            e = v - (black ? 0 : 255);
            err_cur[x + 2]  += e * 7;
            err_next[x]     += e * 3;
            err_next[x + 1] += e * 5;
            err_next[x + 2] += e;
          } else {
            black = lum < 128;
          }
        }

        if (!black)
          continue;
        tx = (int)x + xoff;
        if (tx < 0 || tx >= (int)outwidth || ty < 0 || ty >= (int)height)
          continue;
        out[(size_t)ty * wbytes + (tx >> 3)] &= (unsigned char)~(0x80 >> (tx & 7));
      }
    }

    if (!status && !canceled) {
      printf("SIZE %.1f mm,%.1f mm\r\n", outwidth * 25.4 / dpi_x, height * 25.4 / dpi_y);
      fprintf(stderr, "DEBUG: rastertotspl: image at dot %d of %u\n", xoff, outwidth);
      if (!strcmp(label, "Continuous"))
        fputs("GAP 0 mm,0 mm\r\n", stdout);
      else if (!strcmp(label, "BlackMark"))
        fputs("BLINE 3 mm,0 mm\r\n", stdout);
      else if (!strcmp(label, "Gap2"))
        fputs("GAP 2 mm,0 mm\r\n", stdout);
      else
        fputs("GAP 3 mm,0 mm\r\n", stdout);
      printf("DIRECTION %d,0\r\n", !strcmp(rotate, "On") ? 1 : 0);
      fputs("REFERENCE 0,0\r\n", stdout);
      if (strcmp(darkness, "Default"))
        printf("DENSITY %d\r\n", atoi(darkness));
      if (strcmp(speed, "Default"))
        printf("SPEED %d\r\n", atoi(speed));
      fputs("CLS\r\n", stdout);
      printf("BITMAP 0,0,%u,%u,0,", wbytes, height);
      fwrite(out, 1, (size_t)wbytes * height, stdout);
      printf("\r\nPRINT 1,%u\r\n", copies);
      fflush(stdout);
      fprintf(stderr, "PAGE: %d %u\n", page, copies);
    }

    free(line);
    free(out);
    free(err_cur);
    free(err_next);
    if (status)
      break;
  }

  cupsRasterClose(ras);
  if (fd)
    close(fd);
  if (ppd)
    ppdClose(ppd);
  cupsFreeOptions(num_options, options);

  if (page == 0) {
    fputs("ERROR: No pages found\n", stderr);
    return 1;
  }
  return status;
}
