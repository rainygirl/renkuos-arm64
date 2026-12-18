/*
 * Copyright 2026, RenkuOS. Distributed under the terms of the MIT License.
 */


/*!	OpenGL through Haiku's GL kit, the way an application gets it: a
	BGLView in a window, a clear and a triangle, glReadPixels. Prints the
	renderer, the version and two pixels, and checks them.

	glprobe [--keep]   exit 0 when the pixels are right; --keep leaves the
	                   window up for a few seconds (a picture of it)
*/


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
	setvbuf(stdout, NULL, _IONBF, 0);
	BApplication app("application/x-vnd.RenkuOS-glprobe");

	BWindow* window = new BWindow(BRect(100, 100, 227, 227), "glprobe",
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

	if (keep)
		snooze(8000000);
	window->Lock();
	window->Quit();
	return ok ? 0 : 1;
}
