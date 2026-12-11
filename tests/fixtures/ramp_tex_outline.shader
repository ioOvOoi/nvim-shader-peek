Shader "Fixture/RampTexOutLine"
{
    Properties
    {
        _BaseColor ("Base Color", Color) = (1, 1, 1, 1)
        _RampTex ("Ramp Texture", 2D) = "white" {}
        _RampBlend ("Ramp Blend", Range(0, 1)) = 1
        _OutlineWidth ("Outline Width", Range(0, 1)) = 0.03
    }

    SubShader
    {
        Pass
        {
            CGPROGRAM
            #pragma vertex vert
            #pragma fragment frag

            float4 _BaseColor;
            float _RampBlend;
            float _OutlineWidth;

            float4 frag() : SV_Target
            {
                return float4(1, 0, 0, 1);
            }
            ENDCG
        }
    }
}
