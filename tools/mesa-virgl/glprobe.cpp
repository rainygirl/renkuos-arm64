/*
 * Copyright 2026, RenkuOS. Distributed under the terms of the MIT License.
 */


/*!	OpenGL through Haiku's GL kit, the way an application gets it: a
	BGLView in a window, a clear and a triangle, glReadPixels. Prints the
	renderer, the version and two pixels, and checks them.

	glprobe [--keep]   exit 0 when the pixels are right; --keep leaves the
	                   window up for a few seconds (a picture of it)
	glprobe --bench <seconds>
	                   then draws frames (a lit, spinning mesh of 20000
	                   triangles in a 512x512 window) for that long and
	                   prints "fps: <frames a second>"
*/


#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include <Application.h>
#include <GLView.h>
#include <Window.h>

#include <GL/gl.h>


static bool
near(const GLubyte* pixel, int r, int g, int b)
{
	return abs(pixel[0] - r) <= 3 && abs(pixel[1] - g) <= 3
		&& abs(pixel[2] - b) <= 3;
}


int
main(int argc, char** argv)
{
	bool keep = argc > 1 && strcmp(argv[1], "--keep") == 0;
	double benchSeconds = 0;
	if (argc > 2 && strcmp(argv[1], "--bench") == 0)
		benchSeconds = atof(argv[2]);
	setvbuf(stdout, NULL, _IONBF, 0);
	BApplication app("application/x-vnd.RenkuOS-glprobe");

	BRect frame(100, 100, 227, 227);
	if (benchSeconds > 0)
		frame.Set(100, 100, 611, 611);
	BWindow* window = new BWindow(frame, "glprobe",
		B_TITLED_WINDOW, B_NOT_RESIZABLE | B_NOT_ZOOMABLE);
	BGLView* view = new BGLView(window->Bounds(), "gl", B_FOLLOW_ALL_SIDES, 0,
		BGL_RGB | BGL_DOUBLE | BGL_DEPTH);
	printf("glprobe: view made\n");
	window->AddChild(view);
	window->Show();
	snooze(500000);
	printf("glprobe: window shown\n");

	view->LockGL();
	printf("glprobe: GL locked\n");
	const char* renderer = (const char*)glGetString(GL_RENDERER);
	const char* version = (const char*)glGetString(GL_VERSION);
	printf("GL_RENDERER: %s\n", renderer != NULL ? renderer : "(none)");
	printf("GL_VERSION: %s\n", version != NULL ? version : "(none)");

	glViewport(0, 0, 128, 128);
	glClearColor(0.25f, 0.5f, 0.75f, 1.0f);
	glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);
	glMatrixMode(GL_PROJECTION);
	glLoadIdentity();
	glMatrixMode(GL_MODELVIEW);
	glLoadIdentity();
	glBegin(GL_TRIANGLES);
	glColor3f(1.0f, 0.0f, 0.0f);
	glVertex2f(-0.8f, -0.8f);
	glVertex2f(0.8f, -0.8f);
	glVertex2f(0.0f, 0.8f);
	glEnd();
	glFinish();

	GLubyte center[4] = {}, corner[4] = {};
	glReadPixels(64, 50, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, center);
	glReadPixels(2, 125, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, corner);
	GLenum error = glGetError();
	printf("glprobe: read back\n");
	view->SwapBuffers();
	printf("glprobe: swapped\n");
	view->UnlockGL();

	printf("center: %u %u %u, corner: %u %u %u, glGetError %#x\n",
		center[0], center[1], center[2], corner[0], corner[1], corner[2],
		error);
	bool ok = near(center, 255, 0, 0) && near(corner, 64, 128, 191)
		&& error == GL_NO_ERROR;
	printf("%s  the triangle and the clear colour %s\n", ok ? "ok  " : "FAIL",
		ok ? "came back" : "did not come back");

	if (ok && benchSeconds > 0) {
		// a mesh of 100x100 quads, lit, spinning: enough per frame that the
		// renderer, not the swap, is what is measured
		view->LockGL();
		glViewport(0, 0, 512, 512);
		glEnable(GL_DEPTH_TEST);
		glEnable(GL_LIGHTING);
		glEnable(GL_LIGHT0);
		glEnable(GL_COLOR_MATERIAL);
		GLfloat light[] = { 0.5f, 0.5f, 1.0f, 0.0f };
		glLightfv(GL_LIGHT0, GL_POSITION, light);
		glMatrixMode(GL_PROJECTION);
		glLoadIdentity();
		glOrtho(-1.5, 1.5, -1.5, 1.5, -3, 3);
		glMatrixMode(GL_MODELVIEW);
		bigtime_t start = system_time();
		int frames = 0;
		while (system_time() - start < (bigtime_t)(benchSeconds * 1000000)) {
			glClearColor(0.1f, 0.1f, 0.2f, 1.0f);
			glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);
			glLoadIdentity();
			glRotatef(frames * 2.0f, 1.0f, 1.0f, 0.3f);
			glColor3f(0.9f, 0.5f, 0.2f);
			const int n = 100;
			for (int i = 0; i < n; i++) {
				glBegin(GL_TRIANGLE_STRIP);
				for (int j = 0; j <= n; j++) {
					for (int k = 0; k < 2; k++) {
						float u = (float)(i + k) / n * 6.2832f;
						float v = (float)j / n * 3.1416f;
						float x = sinf(v) * cosf(u), y = sinf(v) * sinf(u),
							z = cosf(v);
						glNormal3f(x, y, z);
						glVertex3f(x, y, z);
					}
				}
				glEnd();
			}
			view->SwapBuffers();
			frames++;
		}
		double seconds = (system_time() - start) / 1000000.0;
		view->UnlockGL();
		printf("fps: %.1f (%d frames in %.1f s)\n", frames / seconds, frames,
			seconds);
	}

	if (keep)
		snooze(8000000);
	window->Lock();
	window->Quit();
	return ok ? 0 : 1;
}
