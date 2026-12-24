<?xml version="1.0" encoding="UTF-8"?>
<!-- 8 tiles of 8x8 in a 32x16 sheet. Local ids (1-based): 1 solid by property, 2 solid by collision
     object, 3 has a collision object but solid=false, 4 animated water, 5 collides=true. -->
<tileset version="1.10" tiledversion="1.10.2" name="fixture" tilewidth="8" tileheight="8" tilecount="8" columns="4">
 <properties>
  <property name="kind" value="fixture"/>
 </properties>
 <tileoffset x="1" y="-2"/>
 <image source="img/fixture_tiles.png" width="32" height="16"/>
 <tile id="0">
  <properties>
   <property name="solid" type="bool" value="true"/>
  </properties>
 </tile>
 <tile id="1">
  <objectgroup draworder="index" id="2">
   <object id="1" x="0" y="4" width="8" height="4"/>
  </objectgroup>
 </tile>
 <tile id="2">
  <properties>
   <property name="solid" type="bool" value="false"/>
  </properties>
  <objectgroup draworder="index" id="2">
   <object id="1" x="0" y="0">
    <polygon points="0,0 8,0 0,8"/>
   </object>
  </objectgroup>
 </tile>
 <tile id="3" type="water">
  <animation>
   <frame tileid="3" duration="100"/>
   <frame tileid="4" duration="150"/>
  </animation>
 </tile>
 <tile id="4">
  <properties>
   <property name="collides" type="bool" value="true"/>
  </properties>
 </tile>
</tileset>
