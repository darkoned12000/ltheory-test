#ifndef PHX_Draw
#define PHX_Draw

#include "Common.h"
#include "Box3.h"
#include "Vec2.h"

/* TODO : This API is a bit hapazard with respect to using floats or vectors. */

/* --- Shared API ----------------------------------------------------------- */

PHX_API void  Draw_Clear         (float r, float g, float b, float a);
PHX_API void  Draw_ClearDepth    (float d);
PHX_API void  Draw_Color         (float r, float g, float b, float a);
PHX_API void  Draw_Flush         ();
PHX_API void  Draw_FlushPending  ();

/* Pure run-signature comparison for the deferred immediate-draw batch (see
 * Draw.cpp). Returns 1 when both primitives belong to the same deferred run:
 * identical primitive mode and the exact same color + baked-alpha key. Exact
 * float equality is deliberate — a mismatch only fails to merge (safe), while
 * an epsilon-tolerant match could merge visually-different colors. Exported so
 * the merge contract is exercisable headlessly (tools/validate_immdraw.lua). */
PHX_API int   ImmBatch_KeyMatch  (int modeA, float rA, float gA, float bA, float aA,
                                  int modeB, float rB, float gB, float bB, float aB);

/* --- Widget batch (roadmap #15) ---------------------------------------------
 * DrawEx.Rect/Line/Panel/Ring each used to start an SDF widget program, upload
 * per-rect uniforms (size/p1p2/origin/radius/padding + color), draw one padded
 * quad, and stop — ~1,460 program start/stops/frame on the debug panel. Those
 * per-rect uniforms are baked into per-vertex attributes here, so every
 * consecutive batch of same-(shader, blend) rects merges into ONE glDrawArrays
 * under a shared program (see res/shader/vertex/ui/widget.glsl).
 *
 * WidgetShader_* selects the fragment; blend is a BlendMode (Additive/Alpha).
 * The SDF parameter banks map one-to-one onto the old per-rect uniforms:
 *   box   : pa = (size, 0,0)                       pb unused
 *   line  : pa = (p1, p2)      pb = (origin, size)
 *   panel : pa = (padding, size, innerAlpha)       pb = (bevel, 0,0,0)
 *   ring  : pa = (radius, size, 0)                 pb unused
 *   point : pa/pb unused (circular soft field dot)
 * `a` is the final alpha (alpha stack already baked by the caller).
 * Kept in sync with the WidgetShader and blend constants in DrawEx.lua. */
enum {
  WidgetShader_Box   = 0,
  WidgetShader_Line  = 1,
  WidgetShader_Panel = 2,
  WidgetShader_Ring  = 3,
  WidgetShader_Point = 4,
};
PHX_API void Draw_WidgetRect (
  int shader, int blend,
  float x, float y, float sx, float sy,
  float r, float g, float b, float a,
  float pa0, float pa1, float pa2, float pa3,
  float pb0, float pb1, float pb2, float pb3);
PHX_API void  Draw_LineWidth     (float width);
PHX_API void  Draw_PointSize     (float size);
PHX_API void  Draw_PushAlpha     (float a);
PHX_API void  Draw_PopAlpha      ();
PHX_API void  Draw_SmoothLines   (bool);
PHX_API void  Draw_SmoothPoints  (bool);

/* --- 2D API --------------------------------------------------------------- */

PHX_API void  Draw_Border        (float s, float x, float y, float w, float h);
PHX_API void  Draw_Line          (float x1, float y1, float x2, float y2);
PHX_API void  Draw_Point         (float x, float y);
PHX_API void  Draw_Poly          (Vec2f const* points, int count);
PHX_API void  Draw_Quad          (Vec2f const* p1, Vec2f const* p2, Vec2f const* p3, Vec2f const* p4);
PHX_API void  Draw_Rect          (float x, float y, float sx, float sy);
PHX_API void  Draw_Tri           (Vec2f const* p1, Vec2f const* p2, Vec2f const* p3);

/* --- Instanced API ---------------------------------------------------------- */

/* Raw instanced draw for SSBO-driven geometry (GPU particles etc.): no
 * attributes are bound; the active vertex shader sources everything from
 * gl_VertexID / gl_InstanceID and its own buffer bindings. `mode` is a raw
 * GL primitive enum (GL_TRIANGLES = 4). */
PHX_API void  Draw_DrawArraysInstanced (int mode, int first, int count, int primcount);

/* --- 3D API --------------------------------------------------------------- */

PHX_API void  Draw_Axes          (Vec3f const* pos,
                                  Vec3f const* x,
                                  Vec3f const* y,
                                  Vec3f const* z,
                                  float scale,
                                  float alpha);
PHX_API void  Draw_Box3          (Box3f const* box);
PHX_API void  Draw_Line3         (Vec3f const* p1, Vec3f const* p2);
PHX_API void  Draw_Plane         (Vec3f const* p, Vec3f const* n, float scale);
PHX_API void  Draw_Point3        (float x, float y, float z);
PHX_API void  Draw_Poly3         (Vec3f const* points, int count);
PHX_API void  Draw_Quad3         (Vec3f const* p1, Vec3f const* p2, Vec3f const* p3, Vec3f const* p4);
PHX_API void  Draw_Sphere        (Vec3f const* p, float r);
PHX_API void  Draw_Tri3          (Vec3f const* p1, Vec3f const* p2, Vec3f const* p3);

#endif
