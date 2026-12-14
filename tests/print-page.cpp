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
			// "한글 인쇄"
	}
};


int
main()
{
	BApplication app("application/x-vnd.Renku-print-page");

	BPrintJob job("RenkuOS print test");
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
