// Explicit-container fragment for the proposed D7 rules.
// The lexer supplies one logical value. The typer checks schema constraints.
Container = List / Map / Arguments
List = "[" Space* (&OwnComma ListEntry (Separator ListEntry)+ / !OwnComma (SpaceValue (Space+ SpaceValue)*)?) Space* "]"
ListEntry = CommaValue Space* &(CommaBoundary / "]")
Map = "{" Space* (&OwnComma MapEntry (Separator MapEntry)+ / !OwnComma (MapPair (Space+ MapPair)*)?) Space* "}"
MapEntry = Key Space* Colon CommaValue Space* &(CommaBoundary / "}")
MapPair = Key Space* Colon SpaceValue
Arguments = "(" Space* (&OwnComma CommaArguments / !OwnComma SpaceArguments?) Space* ")"
CommaArguments = CommaNamed (Separator CommaNamed)*
               / CommaPosition (Separator CommaPosition)* (Separator CommaNamed)*
CommaPosition = CommaValue Space* &(CommaBoundary / ")")
CommaNamed = Key "=" CommaPosition
SpaceArguments = Named (Space+ Named)*
               / SpacePosition (Space+ SpacePosition)* (Space+ Named)*
SpacePosition = !Named SpaceValue
Named = Key "=" SpaceValue

SpaceValue = Quoted / Container / Bare
CommaValue = Quoted / Container / Bare (Space+ Bare)*
Key = Quoted / Bare
Bare = (!(Space / Equals / ColonBoundary / CommaBoundary / TrailingPunctuation / Reserved) .)+
OwnComma = (Quoted / Container / !(Bracket / '"' / CommaBoundary / "\n") .)* CommaBoundary
TrailingPunctuation = [,:] &("]" / "}" / ")")
Separator = Space* "," Space+
CommaBoundary = "," &Space
ColonBoundary = ":" &Space
Colon = ":" Space+
Equals = "="
Reserved = Bracket / '"' / WhiteSpace / [\u0000-\u001f\u007f]
Bracket = "[" / "]" / "{" / "}" / "(" / ")"
Quoted = '"' (Escape / [^"\\\u0000-\u001f\u007f])* '"'
Escape = "\\" (["\\/bfnrt] / "u" Hex Hex Hex Hex)
Hex = [0-9a-fA-F]
Space = " "
