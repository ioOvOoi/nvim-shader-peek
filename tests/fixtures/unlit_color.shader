Shader "Fixture/UnlitColor"
{
    Properties
    {
        // _Color 是代码读的名字；"Base Color" 是面板显示的名字。
        // Color 是属性类型；括号里的四个数是默认 RGBA。
        _Color ("Base Color", Color) = (1, 1, 1, 1)
    }

    SubShader
    {
        Pass
        {
            CGPROGRAM
            #pragma vertex vert
            #pragma fragment frag

            float4 _Color;

            float4 vert(float4 vertex : POSITION) : SV_POSITION
            {
                return UnityObjectToClipPos(vertex);
            }

            float4 frag() : SV_Target
            {
                return _Color;
            }
            ENDCG
        }
    }
}
