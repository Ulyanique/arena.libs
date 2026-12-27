/* Proves the vendored PDFium shared library is usable: opens a PDF, counts
 * pages, reads the first page box. Build:
 *   gcc pdf_pages.c -I$PDFIUM_ROOT/include -L$PDFIUM_ROOT/lib -lpdfium -o pdf_pages
 */
#include <fpdfview.h>
#include <stdio.h>

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "usage: %s file.pdf\n", argv[0]);
        return 2;
    }
    FPDF_InitLibrary();
    FPDF_DOCUMENT doc = FPDF_LoadDocument(argv[1], NULL);
    if (!doc) {
        fprintf(stderr, "cannot load %s (pdfium error %lu)\n", argv[1],
                (unsigned long)FPDF_GetLastError());
        FPDF_DestroyLibrary();
        return 1;
    }
    int pages = FPDF_GetPageCount(doc);
    double w = 0, h = 0;
    if (pages > 0) {
        FPDF_PAGE page = FPDF_LoadPage(doc, 0);
        if (page) {
            w = FPDF_GetPageWidthF(page);
            h = FPDF_GetPageHeightF(page);
            FPDF_ClosePage(page);
        }
    }
    printf("pdfium works: %d page(s), first page %.0fx%.0f pt\n", pages, w, h);
    FPDF_CloseDocument(doc);
    FPDF_DestroyLibrary();
    return pages == 1 ? 0 : 1;
}
