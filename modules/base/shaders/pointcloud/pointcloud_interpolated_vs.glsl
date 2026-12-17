/*****************************************************************************************
 *                                                                                       *
 * OpenSpace                                                                             *
 *                                                                                       *
 * Copyright (c) 2014-2026                                                               *
 *                                                                                       *
 * Permission is hereby granted, free of charge, to any person obtaining a copy of this  *
 * software and associated documentation files (the "Software"), to deal in the Software *
 * without restriction, including without limitation the rights to use, copy, modify,    *
 * merge, publish, distribute, sublicense, and/or sell copies of the Software, and to    *
 * permit persons to whom the Software is furnished to do so, subject to the following   *
 * conditions:                                                                           *
 *                                                                                       *
 * The above copyright notice and this permission notice shall be included in all copies *
 * or substantial portions of the Software.                                              *
 *                                                                                       *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED,   *
 * INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A         *
 * PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT    *
 * HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF  *
 * CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE  *
 * OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.                                         *
 ****************************************************************************************/

#version 460 core

#include "powerscaling/powerscaling_vs.glsl"

layout(location = 0) in vec3 in_position0;
layout(location = 1) in vec3 in_position1;

// Only used if spline interpolation is desired
layout(location = 2) in vec3 in_positionBefore;
layout(location = 3) in vec3 in_positionAfter;

// @TODO: (2026-12-15, JonathanBenz) Pack these floats into vec2, lessen attribute count?
layout(location = 4) in float in_colorParameter0;
layout(location = 5) in float in_colorParameter1;
layout(location = 6) in float in_scalingParameter0;
layout(location = 7) in float in_scalingParameter1;

layout(location = 8) in float in_textureLayer;

layout(location = 9) in vec4 in_orientation0; // quaternion
layout(location = 10) in vec4 in_orientation1; // quaternion

layout(location = 11) in vec3 in_pointColor0;
layout(location = 12) in vec3 in_pointColor1;

layout(location = 13) in vec3 in_velocity0;
layout(location = 14) in vec3 in_velocity1;
layout(location = 15) in vec2 in_speeds; // Attribute limit!

out Data {
  flat float textureLayer;
  flat float colorParameter;
  flat vec3 pointColor;
  flat float scalingParameter;
  flat vec4 orientation; // quaternion
  flat vec3 velocity;
  flat float speed;
} out_data;

uniform int useProperMotion;
uniform float diffTime;

uniform bool useSpline;
uniform float interpolationValue;

uniform bool scaleByPointSpeed;
uniform bool reverseInterpolation;
uniform bool hasSpeedData;
uniform vec2 speedRange;

float interpolateValue(float v0, float v1, float t) {
  const float Epsilon = 1E-7;
  const float NaN = log(-1.0); // undefined
  // To make sure we render values at knots with neighboring missing values,
  // check 0 and 1 explicitly
  if (abs(t) < Epsilon) {
    return v0;
  }
  if (abs(1.0 - t) < Epsilon) {
    return v1;
  }
  bool isMissing = isnan(v0) || isnan(v1);
  return isMissing ? NaN : mix(v0, v1, t);
}

vec3 interpolateCatmullRom(float t, vec3 p0, vec3 p1, vec3 p2, vec3 p3) {
  float t2 = t * t;
  float t3 = t2 * t;
  return 0.5 * (
    2.0 * p1 +
    t * (p2 - p0) +
    t2 * (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) +
    t3 * (3.0 * p1 - p0  - 3.0 * p2 + p3)
  );
}

// Quaternion math from: https://gist.github.com/mattatz/40a91588d5fb38240403f198a938a593
vec4 quaternionSlerp(vec4 a, vec4 b, float t) {
  // if either input is zero, return the other.
  if (length(a) == 0.0) {
    return length(b) == 0.0 ? vec4(0.0, 0.0, 0.0, 1.0) : b;
  }
  else if (length(b) == 0.0) {
    return a;
  }

  float cosHalfAngle = a.w * b.w + dot(a.xyz, b.xyz);

  if (cosHalfAngle >= 1.0 || cosHalfAngle <= -1.0) {
    return a;
  }
  else if (cosHalfAngle < 0.0) {
    b.xyz = -b.xyz;
    b.w = -b.w;
    cosHalfAngle = -cosHalfAngle;
  }

  float blendA;
  float blendB;
  if (cosHalfAngle < 0.99) {
    // Do proper slerp for big angles
    float halfAngle = acos(cosHalfAngle);
    float sinHalfAngle = sin(halfAngle);
    float oneOverSinHalfAngle = 1.0 / sinHalfAngle;
    blendA = sin(halfAngle * (1.0 - t)) * oneOverSinHalfAngle;
    blendB = sin(halfAngle * t) * oneOverSinHalfAngle;
  }
  else {
    // Do lerp if angle is really small
    blendA = 1.0 - t;
    blendB = t;
  }

  vec4 result = vec4(blendA * a.xyz + blendB * b.xyz, blendA * a.w + blendB * b.w);
  return length(result) > 0.0 ? normalize(result) : vec4(0.0, 0.0, 0.0, 1.0);
}

float bezierEase(float u, float middle) {
  float v = 1.0 - u;

  return u * u * (
    6.0 * middle * v * v +
    4.0 * u * v +
    u * u
  );
}

void main() {
  float t = interpolationValue;

  if (scaleByPointSpeed && speedRange.y > speedRange.x) {
  float speed0 = hasSpeedData ? in_speeds.x : length(in_velocity0);
  float speed1 = hasSpeedData ? in_speeds.y : length(in_velocity1);

  float speed = 0.5 * (speed0 + speed1);

  float normalizedSpeed = clamp(
    (speed - speedRange.x) / (speedRange.y - speedRange.x),
    0.0, 1.0
  );

  const float MaxTimeReduction = 0.3;
  const float MaxExponent = 64.0;

  float durationFactor = 1.0 - MaxTimeReduction * normalizedSpeed;
  float exponent = mix(1.0, MaxExponent, normalizedSpeed);

  // Calculate elapsed time in the direction of travel
  float elapsed = reverseInterpolation ? 1.0 - t : t;

  // Apply dynamic easing
  float progress = smoothstep(0.0, durationFactor, elapsed);
  float remaining = pow(1.0 - progress, exponent);

  // Convert back to the original interpolation direction
  t = reverseInterpolation ? remaining : 1.0 - remaining;
}

  out_data.colorParameter = interpolateValue(in_colorParameter0, in_colorParameter1, t);
  out_data.pointColor = mix(in_pointColor0, in_pointColor1, t);
  out_data.scalingParameter = interpolateValue(in_scalingParameter0, in_scalingParameter1,
    t);
  out_data.velocity = mix(in_velocity0, in_velocity1, t);
  out_data.speed = interpolateValue(in_speeds.x, in_speeds.y, t);

  vec3 position = mix(in_position0, in_position1, t);
  if (useSpline) {
    position = interpolateCatmullRom(t, in_positionBefore, in_position0, in_position1,
      in_positionAfter);
  }

  out_data.orientation = quaternionSlerp(in_orientation0, in_orientation1, t);
  out_data.textureLayer = in_textureLayer;

  // @TODO: Only have this active when the data is at Step 0. If the data is interpolated,
  // then proper motion should not affect the points!
  //if (useProperMotion == 1) {
  //  dvec3 offsetInParsec = dvec3(in_velocity) * double(diffTime) * 1000.0;
  //  vec3 pos = in_position + vec3(offsetInParsec);
  //  gl_Position = vec4(pos, 1.0);
  //}

  gl_Position = vec4(position, 1.0);
}
