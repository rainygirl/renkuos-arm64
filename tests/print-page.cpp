/*
 * print-page: prints one page to RenkuOS's default printer, with the
 * printer's default settings and no dialog -- for tests/desktop-e2e.sh's
 * printing check (E2E_PRINT_BIN), run inside the guest. A box, a line of
 * text and a line of Hangul, so the PDF shows the page made it whole.
 *
 * Built with the cross compiler of a RenkuOS/Source build for arm64, e.g.
 *   aarch64-unknown-haiku-g++ -o print-page tests/print-page.cpp -lbe
 */

#include <Application.h>
#include <Bitmap.h>
#include <Messenger.h>
#include <PrintJob.h>
#include <View.h>
#include <Window.h>

#include <stdio.h>


class PageView : public BView {
public:
	PageView(BRect frame)
		:
		BView(frame, "page", B_FOLLOW_NONE, B_WILL_DRAW)
	{
	}

	void Draw(BRect)
	{
		SetHighColor(0, 0, 0);
		StrokeRect(BRect(20, 20, 220, 120));
		SetHighColor(200, 0, 0);
		FillRect(BRect(40, 40, 100, 100));
		SetHighColor(0, 0, 0);
		SetFontSize(18);
		DrawString("RenkuOS print test", BPoint(20, 160));
		DrawString("\xed\x95\x9c\xea\xb8\x80 \xec\x9d\xb8\xec\x87\x84", BPoint(20, 190));
		// a curve, and a bitmap with transparency: the PDF's paths and images
		StrokeEllipse(BRect(240, 20, 340, 120));
		BBitmap bitmap(BRect(0, 0, 15, 15), B_RGBA32);
		uint8* bits = (uint8*)bitmap.Bits();
		for (int y = 0; y < 16; y++) {
			for (int x = 0; x < 16; x++) {
				uint8* pixel = bits + y * bitmap.BytesPerRow() + x * 4;
				pixel[0] = 255;
				pixel[1] = 0;
				pixel[2] = 0;
				pixel[3] = (x + y) % 2 == 0 ? 255 : 0;
			}
		}
		SetDrawingMode(B_OP_ALPHA);
		DrawBitmap(&bitmap, BRect(360, 20, 423, 83));
		SetDrawingMode(B_OP_COPY);
			// "한글 인쇄"
	}
};


int
main()
{
	BApplication app("application/x-vnd.Renku-print-page");

	BPrintJob job("RenkuOS print test");
	// the default printer's default settings, as its Page Setup would
	// give them (BeginJob() needs settings; 'pdef' is print_server's
	// PSRV_GET_DEFAULT_SETTINGS)
	BMessenger printServer("application/x-vnd.Be-PSRV");
	BMessage request('pdef');
	BMessage settings;
	if (printServer.SendMessage(&request, &settings) != B_OK
		|| settings.IsEmpty()) {
		fprintf(stderr, "print-page: print_server gave no settings\n");
		return 1;
	}
	job.SetSettings(new BMessage(settings));
	job.BeginJob();
	if (!job.CanContinue()) {
		fprintf(stderr, "print-page: could not start a job (no default printer?)\n");
		return 1;
	}

	BRect printable = job.PrintableRect();
	BRect frame(0, 0, printable.Width(), printable.Height());
	BWindow* window = new BWindow(frame, "print-page", B_NO_BORDER_WINDOW_LOOK,
		B_NORMAL_WINDOW_FEEL, 0);
	PageView* view = new PageView(frame);
	window->AddChild(view);
	window->Lock();
	job.DrawView(view, frame, BPoint(0, 0));
	job.SpoolPage();
	window->Unlock();

	if (!job.CanContinue()) {
		fprintf(stderr, "print-page: spooling failed\n");
		return 1;
	}
	job.CommitJob();
	printf("print-page: spooled one page\n");

	window->Lock();
	window->Quit();
	return 0;
}
